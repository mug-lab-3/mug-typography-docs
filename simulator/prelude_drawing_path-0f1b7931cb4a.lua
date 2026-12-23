-- Simulator-only companion to prelude.lua: the pure-Lua mt.svg_path /
-- MtDrawingPath implementation.
--
-- The host plugin does NOT load this file. There, mt.svg_path is implemented in
-- C++ (installPathScriptFunctions in src/scripting/ScriptPathBindings.cc) and
-- builds a real path, so this Lua version would only be dead weight - the
-- CMake prelude embedding deliberately covers prelude.lua alone.
--
-- The simulator has no native path type, so it keeps the geometry as SVG path
-- data and lets the renderer parse it later. Behaviour must stay observably identical to
-- the C++ implementation: when you change one side, change the other. See
-- tests/scripting/ScriptEngine for the behaviour the native side pins
-- (units-per-em normalization, view_box centring, read-only compiled templates).
--
-- Loaded as a chunk of its own right after prelude.lua, before the sandbox runs, so the
-- same purity rules apply: Lua 5.4 only, no I/O. It depends on the host
-- through __mtInternal (the host scopes, read at load) and __mtPathShapeMethods (read at
-- load); the argument checker __mtInternal.checkArgument is looked up on every call
-- because the diagnostics chunk installs it later than this chunk loads. The
-- simulator puts locals for the standard functions and libraries in front of this
-- file (kStandardLibraryLocals), so a script that replaces one cannot change what
-- the checks here refuse. A string method call would still reach the script's
-- string table, so string functions are called through the local string instead.

---@class MtDrawingPath
local drawingPathMethods = {}
local setDrawingPathMetatable = setmetatable

-- The plugin's path functions are native, so a script pays only for the instruction that calls one. Each
-- function here that the plugin implements in C holds a host scope for its whole run, which keeps the work
-- out of the script's instruction count; a script callback it runs is counted with hostSuspend and hostResume.
local hostEnter, hostScope = __mtInternal.hostEnter, __mtInternal.hostScope
local hostSuspend, hostResume = __mtInternal.hostSuspend, __mtInternal.hostResume

-- The host's paths are userdata: scripts see only their methods. Each public path here is an empty
-- table, and its state lives in this weak table, so a script can neither read nor write it directly.
local pathStates = setDrawingPathMetatable({}, { __mode = "k" })

local function refuseDrawingPathAccess()
    hostEnter()
    local hostCall <close> = hostScope
    error("MtDrawingPath values expose only their methods; they cannot be written, iterated or measured", 2)
end

local drawingPathMetatable = {
    __index = drawingPathMethods,
    __newindex = refuseDrawingPathAccess,
    __pairs = refuseDrawingPathAccess,
    __len = refuseDrawingPathAccess,
}

local function stateOf(path)
    local state = pathStates[path]
    assert(state ~= nil, "expected an MtDrawingPath")
    return state
end

local kMaximumVerticesPerPath = 65536
local kMaximumVerticesMessage = "path exceeds the maximum of 65536 vertices"

-- A path keeps its SVG data as fragments that are joined once when the text is read, so building a path does not
-- copy the text built so far at every call. Every writer of the text goes through setPathSvg or appendPathFragment;
-- the host reads `svg` and gets the joined text.
local pathStateMetatable = {
    __index = function(state, key)
        local text = nil
        if key == "svg" then
            text = table.concat(state.__fragments, " ")
            state.__fragments = text ~= "" and { text } or {}
            state.svg = text
        end
        return text
    end,
}

-- The point count and the last verb are the plugin's: they decide how many vertices a call adds.
local function setPathSvg(path, text, points, lastVerb)
    path.__fragments = text ~= "" and { text } or {}
    path.svg = text
    path.__points = points
    path.__last_verb = lastVerb
    path.__counts_pending = nil
end

-- The host's path records (the paths of shapes and glyph parts) are written into a path through this, the one
-- way besides setPathSvg to put text into a path. Their data was validated when the record was made.
function __mtInternal.adoptPathData(path, text)
    path.__fragments = text ~= "" and { text } or {}
    path.svg = text
    path.__points, path.__last_verb = 0, nil
    path.__counts_pending = text ~= "" or nil
end

local function appendPathFragment(path, text)
    path.__fragments[#path.__fragments + 1] = text
    path.svg = nil
end

-- Path data a host record hands over (adoptPathData) is not parsed until a call needs the point count or the last
-- verb, so a path nobody appends to costs no parse each frame.
local ensurePathCounts

local kPointsOfCommand = { move = 1, line = 1, quad = 2, cubic = 3, close = 0 }

local function describeCommands(commands)
    local points = 0
    for _, command in ipairs(commands) do
        points = points + kPointsOfCommand[command.command]
    end
    local last = commands[#commands]
    local lastVerb = nil
    if last ~= nil then
        lastVerb = (last.command == "move" or last.command == "close") and last.command or "other"
    end
    return points, lastVerb
end
local kNormalizedPathUnitsPerEm = 1000.0
local kMaximumAbsoluteCoordinate = 10000000.0
local mappedPointsInExecution = 0

local function finitePathCoordinate(value)
    return type(value) == "number" and value == value and value ~= math.huge and
        value ~= -math.huge and math.abs(value) <= kMaximumAbsoluteCoordinate
end

-- Every pattern is anchored at the cursor: an unanchored find rescans the rest of a long
-- argument list for each number.
local function readPathNumber(source, cursor, limitCoordinates)
    local startIndex, endIndex = string.find(source, "^[+-]?%d+%.?%d*", cursor)
    if startIndex == nil then
        startIndex, endIndex = string.find(source, "^[+-]?%.%d+", cursor)
    end
    assert(startIndex ~= nil, "SVG path contains an invalid numeric coordinate")
    local exponentMarker = string.sub(source, endIndex + 1, endIndex + 1)
    if exponentMarker == "e" or exponentMarker == "E" then
        local exponentStart, exponentEnd = string.find(source, "^[eE][+-]?%d+", endIndex + 1)
        assert(exponentStart ~= nil, "SVG path contains an invalid numeric exponent")
        endIndex = exponentEnd
    end
    local value = tonumber(string.sub(source, startIndex, endIndex))
    assert(value ~= nil and (not limitCoordinates or finitePathCoordinate(value)),
        "SVG path coordinate must be finite and within +/-10000000")
    return value, endIndex + 1
end

local function skipPathSeparators(source, cursor)
    local _, separatorEnd = string.find(source, "^[%s,]*", cursor)
    return separatorEnd + 1
end

local function pathNumbers(source, limitCoordinates)
    local result = {}
    local cursor = skipPathSeparators(source, 1)
    while cursor <= #source do
        result[#result + 1], cursor = readPathNumber(source, cursor, limitCoordinates)
        cursor = skipPathSeparators(source, cursor)
    end
    return result
end

-- Flags are read one character at a time because SVG lets them run together ("a1 1 0 00 1 1").
local function pathArcArguments(source, limitCoordinates)
    local arcs = {}
    local cursor = skipPathSeparators(source, 1)
    while cursor <= #source do
        local arc = {}
        for _, field in ipairs({ "radius_x", "radius_y", "rotation", "large_arc", "sweep", "end_x", "end_y" }) do
            assert(cursor <= #source, "SVG arc command is missing coordinates")
            if field == "large_arc" or field == "sweep" then
                local flag = string.sub(source, cursor, cursor)
                assert(flag == "0" or flag == "1", "SVG arc flag must be 0 or 1")
                arc[field] = flag == "1"
                cursor = cursor + 1
            else
                arc[field], cursor = readPathNumber(source, cursor, limitCoordinates)
            end
            cursor = skipPathSeparators(source, cursor)
        end
        arcs[#arcs + 1] = arc
    end
    assert(#arcs > 0, "SVG arc command is missing coordinates")
    return arcs
end

-- The arc geometry below mirrors ScriptPathGeometry.cc operation for operation, so the plugin and
-- the simulator produce the same points. Angles grow clockwise on the y-down path plane.

local function ellipticalArcPoint(arc, angle)
    local cosine, sine = math.cos(angle), math.sin(angle)
    local rotationCosine, rotationSine = math.cos(arc.rotation), math.sin(arc.rotation)
    return arc.center_x + (arc.radius_x * cosine * rotationCosine) - (arc.radius_y * sine * rotationSine),
        arc.center_y + (arc.radius_x * cosine * rotationSine) + (arc.radius_y * sine * rotationCosine)
end

local function ellipticalArcDirection(arc, angle)
    local cosine, sine = math.cos(angle), math.sin(angle)
    local rotationCosine, rotationSine = math.cos(arc.rotation), math.sin(arc.rotation)
    return (-arc.radius_x * sine * rotationCosine) - (arc.radius_y * cosine * rotationSine),
        (-arc.radius_x * sine * rotationSine) + (arc.radius_y * cosine * rotationCosine)
end

-- Returns { c1x, c1y, c2x, c2y, x, y } per piece of at most 90 degrees.
local function ellipticalArcCubics(arc)
    local kMaximumArcSegmentSweep, kArcSegmentCountTolerance = math.pi / 2.0, 1e-9
    local count = math.max(math.ceil((math.abs(arc.sweep) / kMaximumArcSegmentSweep) - kArcSegmentCountTolerance), 1)
    local pieceSweep = arc.sweep / count
    local controlLength = (4.0 / 3.0) * math.tan(pieceSweep / 4.0)
    local curves = {}
    for index = 0, count - 1 do
        local fromAngle = arc.start + (pieceSweep * index)
        local toAngle = arc.start + (pieceSweep * (index + 1))
        local fromX, fromY = ellipticalArcPoint(arc, fromAngle)
        local toX, toY = ellipticalArcPoint(arc, toAngle)
        local fromDirectionX, fromDirectionY = ellipticalArcDirection(arc, fromAngle)
        local toDirectionX, toDirectionY = ellipticalArcDirection(arc, toAngle)
        curves[#curves + 1] = {
            fromX + (controlLength * fromDirectionX), fromY + (controlLength * fromDirectionY),
            toX - (controlLength * toDirectionX), toY - (controlLength * toDirectionY),
            toX, toY,
        }
    end
    return curves
end

-- SVG endpoint-to-center conversion. Returns "nothing", "line", or "curves" with the curves, the
-- last of which ends exactly on the end point.
local function convertSvgArc(startX, startY, arcArguments)
    local endX, endY = arcArguments.end_x, arcArguments.end_y
    local radiusX, radiusY = math.abs(arcArguments.radius_x), math.abs(arcArguments.radius_y)
    if startX == endX and startY == endY then
        return "nothing", nil
    end
    if radiusX == 0.0 or radiusY == 0.0 then
        return "line", nil
    end
    local rotation = arcArguments.rotation * math.pi / 180.0
    local rotationCosine, rotationSine = math.cos(rotation), math.sin(rotation)
    local halfDeltaX = (startX - endX) / 2.0
    local halfDeltaY = (startY - endY) / 2.0
    local startPrimeX = (rotationCosine * halfDeltaX) + (rotationSine * halfDeltaY)
    local startPrimeY = (-rotationSine * halfDeltaX) + (rotationCosine * halfDeltaY)

    local radiusReach = ((startPrimeX * startPrimeX) / (radiusX * radiusX)) +
        ((startPrimeY * startPrimeY) / (radiusY * radiusY))
    if radiusReach > 1.0 then
        local radiusScale = math.sqrt(radiusReach)
        radiusX = radiusX * radiusScale
        radiusY = radiusY * radiusScale
    end

    local radiusXSquared = radiusX * radiusX
    local radiusYSquared = radiusY * radiusY
    local startPrimeXSquared = startPrimeX * startPrimeX
    local startPrimeYSquared = startPrimeY * startPrimeY
    local numerator = (radiusXSquared * radiusYSquared) - (radiusXSquared * startPrimeYSquared) -
        (radiusYSquared * startPrimeXSquared)
    local denominator = (radiusXSquared * startPrimeYSquared) + (radiusYSquared * startPrimeXSquared)
    local centerFactor = math.sqrt(math.max(0.0, numerator / denominator))
    if arcArguments.large_arc == arcArguments.sweep then
        centerFactor = -centerFactor
    end
    local centerPrimeX = centerFactor * radiusX * startPrimeY / radiusY
    local centerPrimeY = -centerFactor * radiusY * startPrimeX / radiusX

    local startAngle = math.atan((startPrimeY - centerPrimeY) / radiusY, (startPrimeX - centerPrimeX) / radiusX)
    local endAngle = math.atan((-startPrimeY - centerPrimeY) / radiusY, (-startPrimeX - centerPrimeX) / radiusX)
    local sweepAngle = endAngle - startAngle
    if arcArguments.sweep and sweepAngle < 0.0 then
        sweepAngle = sweepAngle + 2.0 * math.pi
    elseif not arcArguments.sweep and sweepAngle > 0.0 then
        sweepAngle = sweepAngle - 2.0 * math.pi
    end

    local curves = ellipticalArcCubics({
        center_x = (rotationCosine * centerPrimeX) - (rotationSine * centerPrimeY) + ((startX + endX) / 2.0),
        center_y = (rotationSine * centerPrimeX) + (rotationCosine * centerPrimeY) + ((startY + endY) / 2.0),
        radius_x = radiusX,
        radius_y = radiusY,
        rotation = rotation,
        start = startAngle,
        sweep = sweepAngle,
    })
    curves[#curves][5], curves[#curves][6] = endX, endY
    return "curves", curves
end

local function normalizePathPoint(path, coordinateX, coordinateY)
    if path.__view_box ~= nil then
        local viewBox = path.__view_box
        local normalizationScale =
            (kNormalizedPathUnitsPerEm * path.__em_scale) / math.max(viewBox[3], viewBox[4])
        return (coordinateX - (viewBox[1] + viewBox[3] * 0.5)) * normalizationScale,
            (coordinateY - (viewBox[2] + viewBox[4] * 0.5)) * normalizationScale
    end
    local normalizationScale = kNormalizedPathUnitsPerEm / path.__units_per_em
    return coordinateX * normalizationScale, coordinateY * normalizationScale
end

-- The inverse of normalizePathPoint for one coordinate: odd value indexes are X, even ones Y.
local function sourceCoordinate(path, valueIndex, value)
    local sourceValue = value * path.__units_per_em / kNormalizedPathUnitsPerEm
    if path.__view_box ~= nil then
        local viewBox = path.__view_box
        local normalizationScale =
            (kNormalizedPathUnitsPerEm * path.__em_scale) / math.max(viewBox[3], viewBox[4])
        local viewBoxCenter = valueIndex % 2 == 1
            and viewBox[1] + viewBox[3] * 0.5
            or viewBox[2] + viewBox[4] * 0.5
        sourceValue = viewBoxCenter + value / normalizationScale
    end
    return sourceValue
end

-- The plugin reads each number against the limit but not the point a relative command reaches or
-- the control point T and S reflect; the simulator refuses those too, since past the limit they are
-- out of the path's contract.
local kReachedCoordinateLimitMessage = "SVG path coordinate must be finite and within +/-10000000"

-- The coordinate limit applies to received SVG data, as on the host. Stored text can go past it once a template is
-- rewritten in path space, for map_points or for the drawing API.
local function parseDrawingPath(path, limitCoordinates)
    -- In the host's order: data that does not start with a letter, then a letter that is not a command.
    assert(string.find(path.svg, "^[%s,]*%a") or string.find(path.svg, "^[%s,]*$"),
        "SVG path data must start with a command")
    -- A letter that is not a command later in the data is refused when the parser reaches it, below.
    assert(string.find(path.svg, "^[%s,]*[MmLlHhVvQqTtCcSsAaZz]") or string.find(path.svg, "^[%s,]*$"),
        "SVG path contains an unsupported command")
    local commands = {}
    local currentX, currentY = 0.0, 0.0
    local contourX, contourY = 0.0, 0.0
    local previousQuadraticX, previousQuadraticY = 0.0, 0.0
    local previousCubicX, previousCubicY = 0.0, 0.0
    local previousCommand = nil
    local function withinLimit(value)
        return not limitCoordinates or finitePathCoordinate(value)
    end
    -- Follows the plugin's Skia path: a segment drawn without a move, at the start or after a close,
    -- starts with a move to the last contour's start (the source origin before any contour), a move
    -- right after a move replaces it, and a contour keeps one close.
    local needsMove = true
    -- Counted as the commands are added so that data from the host stops at the command that crosses the
    -- vertex cap, before a later syntax error, as the plugin's parser does.
    local pointCount = 0

    local function addCommand(command, values)
        if command == "move" then
            needsMove = false
            if #commands > 0 and commands[#commands].command == "move" then
                commands[#commands] = nil
                pointCount = pointCount - 1
            end
        elseif needsMove then
            needsMove = false
            addCommand("move", { contourX, contourY })
        end
        local normalized = {}
        for valueIndex = 1, #values, 2 do
            normalized[valueIndex], normalized[valueIndex + 1] =
                normalizePathPoint(path, values[valueIndex], values[valueIndex + 1])
        end
        commands[#commands + 1] = { command = command, values = normalized }
        pointCount = pointCount + kPointsOfCommand[command]
    end

    for commandToken, argumentText in string.gmatch(path.svg, "([MmLlHhVvQqTtCcSsAaZz])([^MmLlHhVvQqTtCcSsAaZz]*)") do
        -- The plugin reads a command's arguments up to the next letter, so the arguments before a letter that
        -- is not a command are still added, and the vertex cap can stop the data first.
        local unsupportedAt = string.find(argumentText, "[BbDdFfGgIiJjKkNnOoPpRrUuWwXxYy]")
        if unsupportedAt ~= nil then
            argumentText = string.sub(argumentText, 1, unsupportedAt - 1)
        end
        local relative = string.lower(commandToken) == commandToken
        local command = string.upper(commandToken)
        local values = command == "A" and {} or pathNumbers(argumentText, limitCoordinates)
        local valueIndex = 1

        local function readPoint()
            assert(valueIndex + 1 <= #values, "SVG path command is missing coordinates")
            local coordinateX = values[valueIndex]
            local coordinateY = values[valueIndex + 1]
            valueIndex = valueIndex + 2
            if relative then
                coordinateX = coordinateX + currentX
                coordinateY = coordinateY + currentY
                assert(withinLimit(coordinateX) and withinLimit(coordinateY),
                    kReachedCoordinateLimitMessage)
            end
            return coordinateX, coordinateY
        end

        if command == "M" then
            assert(#values >= 2 and #values % 2 == 0, "SVG move command is missing coordinates")
            local first = true
            while valueIndex <= #values do
                currentX, currentY = readPoint()
                addCommand(first and "move" or "line", { currentX, currentY })
                if first then
                    contourX, contourY = currentX, currentY
                    previousCommand = "M"
                else
                    previousCommand = "L"
                end
                first = false
            end
        elseif command == "L" then
            assert(#values >= 2 and #values % 2 == 0, "SVG line command is missing coordinates")
            while valueIndex <= #values do
                currentX, currentY = readPoint()
                addCommand("line", { currentX, currentY })
            end
            previousCommand = "L"
        elseif command == "H" then
            assert(#values >= 1, "SVG horizontal command is missing a coordinate")
            while valueIndex <= #values do
                currentX = values[valueIndex] + (relative and currentX or 0.0)
                assert(withinLimit(currentX), kReachedCoordinateLimitMessage)
                valueIndex = valueIndex + 1
                addCommand("line", { currentX, currentY })
            end
            previousCommand = "H"
        elseif command == "V" then
            assert(#values >= 1, "SVG vertical command is missing a coordinate")
            while valueIndex <= #values do
                currentY = values[valueIndex] + (relative and currentY or 0.0)
                assert(withinLimit(currentY), kReachedCoordinateLimitMessage)
                valueIndex = valueIndex + 1
                addCommand("line", { currentX, currentY })
            end
            previousCommand = "V"
        elseif command == "Q" then
            assert(#values >= 4 and #values % 4 == 0, "SVG quadratic command is missing coordinates")
            while valueIndex <= #values do
                local controlX, controlY = readPoint()
                local endX, endY = readPoint()
                addCommand("quad", { controlX, controlY, endX, endY })
                previousQuadraticX, previousQuadraticY = controlX, controlY
                currentX, currentY = endX, endY
            end
            previousCommand = "Q"
        elseif command == "T" then
            assert(#values >= 2 and #values % 2 == 0, "SVG smooth quadratic command is missing coordinates")
            while valueIndex <= #values do
                local controlX, controlY = currentX, currentY
                if previousCommand == "Q" or previousCommand == "T" then
                    controlX = 2.0 * currentX - previousQuadraticX
                    controlY = 2.0 * currentY - previousQuadraticY
                    assert(withinLimit(controlX) and withinLimit(controlY),
                        kReachedCoordinateLimitMessage)
                end
                local endX, endY = readPoint()
                addCommand("quad", { controlX, controlY, endX, endY })
                previousQuadraticX, previousQuadraticY = controlX, controlY
                currentX, currentY = endX, endY
                previousCommand = "T"
            end
        elseif command == "C" then
            assert(#values >= 6 and #values % 6 == 0, "SVG cubic command is missing coordinates")
            while valueIndex <= #values do
                local firstControlX, firstControlY = readPoint()
                local secondControlX, secondControlY = readPoint()
                local endX, endY = readPoint()
                addCommand("cubic", {
                    firstControlX, firstControlY, secondControlX, secondControlY, endX, endY,
                })
                previousCubicX, previousCubicY = secondControlX, secondControlY
                currentX, currentY = endX, endY
            end
            previousCommand = "C"
        elseif command == "S" then
            assert(#values >= 4 and #values % 4 == 0, "SVG smooth cubic command is missing coordinates")
            while valueIndex <= #values do
                local firstControlX, firstControlY = currentX, currentY
                if previousCommand == "C" or previousCommand == "S" then
                    firstControlX = 2.0 * currentX - previousCubicX
                    firstControlY = 2.0 * currentY - previousCubicY
                    assert(withinLimit(firstControlX) and withinLimit(firstControlY),
                        kReachedCoordinateLimitMessage)
                end
                local secondControlX, secondControlY = readPoint()
                local endX, endY = readPoint()
                addCommand("cubic", {
                    firstControlX, firstControlY, secondControlX, secondControlY, endX, endY,
                })
                previousCubicX, previousCubicY = secondControlX, secondControlY
                currentX, currentY = endX, endY
                previousCommand = "S"
            end
        elseif command == "A" then
            -- previousCommand stays "A" although the arc becomes cubics, so a following S or T does
            -- not reflect the control point of a curve the source never wrote.
            for _, arc in ipairs(pathArcArguments(argumentText, limitCoordinates)) do
                if relative then
                    arc.end_x = arc.end_x + currentX
                    arc.end_y = arc.end_y + currentY
                end
                assert(withinLimit(arc.end_x) and withinLimit(arc.end_y),
                    "SVG arc reaches past the path coordinate limit of +/-10000000")
                local outline, curves = convertSvgArc(currentX, currentY, arc)
                if outline == "line" then
                    addCommand("line", { arc.end_x, arc.end_y })
                elseif outline == "curves" then
                    -- The control points can reach past the end points, so a curve built from
                    -- coordinates within the limit can still leave it.
                    for _, curve in ipairs(curves) do
                        for _, value in ipairs(curve) do
                            assert(withinLimit(value),
                                "SVG arc reaches past the path coordinate limit of +/-10000000")
                        end
                    end
                    for _, curve in ipairs(curves) do
                        addCommand("cubic", curve)
                    end
                end
                currentX, currentY = arc.end_x, arc.end_y
            end
            previousCommand = "A"
        elseif command == "Z" then
            assert(#values == 0, "SVG close command does not accept coordinates")
            if #commands > 0 and commands[#commands].command ~= "close" then
                commands[#commands + 1] = { command = "close", values = {} }
                needsMove = true
            end
            currentX, currentY = contourX, contourY
            previousCommand = "Z"
        end
        if limitCoordinates then
            assert(pointCount <= kMaximumVerticesPerPath, "SVG path exceeds the maximum of 65536 vertices")
        end
        assert(unsupportedAt == nil, "SVG path contains an unsupported command")
    end
    return commands
end

ensurePathCounts = function(path)
    if path.__counts_pending then
        path.__counts_pending = nil
        path.__points, path.__last_verb = describeCommands(parseDrawingPath(path))
    end
end

-- Writes parsed commands back as SVG data in the units of `path`; with no path, in normalized units.
local function svgFromCommands(commands, path)
    local fragments = {}
    local commandLetters = { move = "M", line = "L", quad = "Q", cubic = "C", close = "Z" }
    for _, command in ipairs(commands) do
        fragments[#fragments + 1] = commandLetters[command.command]
        for valueIndex, value in ipairs(command.values) do
            fragments[#fragments + 1] = tostring(path and sourceCoordinate(path, valueIndex, value) or value)
        end
    end
    return table.concat(fragments, " ")
end

-- The host parses SVG data when it receives it, so invalid data fails at the call that handed it over and
-- names that API, not when the path is later drawn or measured. Returns the data to store: the renderer
-- scales every number of it, which would corrupt an arc's flags and rotation, so data with arcs is stored
-- as the commands it becomes, still in its own units.
local function receivedSvg(apiName, state)
    local parsed, result = pcall(parseDrawingPath, state, true)
    if not parsed then
        error(apiName .. ": " .. (string.gsub(tostring(result), "^[^:]+:%d+: ", "")), 0)
    end
    -- A scale far below one unit per em can carry a coordinate within the limit past what the host's
    -- 32-bit float holds, where its path turns to inf or NaN. The host maps each point by a float matrix as
    -- x * scale + translation, with the translation -center * scale for a view box, so every one of those
    -- values must fit.
    local kMaximumFloat = 3.4028234663852886e38
    local scaledValues = {}
    if #result > 0 then
        local viewBox = state.__view_box
        local scaledCenter = { 0.0, 0.0 }
        if viewBox ~= nil then
            local scale = (kNormalizedPathUnitsPerEm * state.__em_scale) / math.max(viewBox[3], viewBox[4])
            scaledCenter = { scale * (viewBox[1] + viewBox[3] * 0.5), scale * (viewBox[2] + viewBox[4] * 0.5) }
            scaledValues = { scale, scaledCenter[1], scaledCenter[2] }
        else
            scaledValues = { kNormalizedPathUnitsPerEm / state.__units_per_em }
        end
        for _, command in ipairs(result) do
            for valueIndex, value in ipairs(command.values) do
                -- The mapped value, and the scaled source value before the translation is added.
                scaledValues[#scaledValues + 1] = value
                scaledValues[#scaledValues + 1] = value + scaledCenter[2 - valueIndex % 2]
            end
        end
    end
    for _, value in ipairs(scaledValues) do
        if not (math.abs(value) <= kMaximumFloat) then
            error(apiName .. ": SVG path coordinate is not finite once scaled to path units", 0)
        end
    end
    -- Canvas draws nothing for data that does not start with a move (leading commas and data of separators
    -- alone included) or that holds a vertical tab, which the plugin reads as a separator. Such data is
    -- stored written out, with the move the plugin adds before a leading segment.
    local stored = state.svg
    if string.find(stored, "[Aa\v]") or not string.find(stored, "^%s*[Mm]") then
        stored = svgFromCommands(result, state)
    end
    local points, lastVerb = describeCommands(result)
    return stored, points, lastVerb
end

local function serializeDrawingPath(path, commands)
    setPathSvg(path, svgFromCommands(commands), describeCommands(commands))
    path.__units_per_em = kNormalizedPathUnitsPerEm
    path.__em_scale = 1.0
    path.__view_box = nil
end

local function requireWritableDrawingPath(path)
    assert(not path.__read_only, "compiled mt.svg_path templates are read-only")
    assert(not path.__mapping_points, "path:map_points callback cannot modify the same path")
end

local function includeBoundsPoint(bounds, coordinateX, coordinateY)
    bounds[1] = math.min(bounds[1], coordinateX)
    bounds[2] = math.min(bounds[2], coordinateY)
    bounds[3] = math.max(bounds[3], coordinateX)
    bounds[4] = math.max(bounds[4], coordinateY)
end

local function quadraticValue(startValue, controlValue, endValue, progress)
    local inverse = 1.0 - progress
    return inverse * inverse * startValue + 2.0 * inverse * progress * controlValue +
        progress * progress * endValue
end

local function cubicValue(startValue, firstControlValue, secondControlValue, endValue, progress)
    local inverse = 1.0 - progress
    return inverse * inverse * inverse * startValue +
        3.0 * inverse * inverse * progress * firstControlValue +
        3.0 * inverse * progress * progress * secondControlValue +
        progress * progress * progress * endValue
end

local function addQuadraticExtrema(progressValues, startValue, controlValue, endValue)
    local denominator = startValue - 2.0 * controlValue + endValue
    if math.abs(denominator) > 1e-12 then
        local progress = (startValue - controlValue) / denominator
        if progress > 0.0 and progress < 1.0 then
            progressValues[#progressValues + 1] = progress
        end
    end
end

local function addCubicExtrema(progressValues, startValue, firstControlValue, secondControlValue, endValue)
    local coefficientA = -startValue + 3.0 * firstControlValue - 3.0 * secondControlValue + endValue
    local coefficientB = 2.0 * (startValue - 2.0 * firstControlValue + secondControlValue)
    local coefficientC = firstControlValue - startValue
    if math.abs(coefficientA) < 1e-12 then
        if math.abs(coefficientB) > 1e-12 then
            local progress = -coefficientC / coefficientB
            if progress > 0.0 and progress < 1.0 then
                progressValues[#progressValues + 1] = progress
            end
        end
    else
        local discriminant = coefficientB * coefficientB - 4.0 * coefficientA * coefficientC
        if discriminant >= 0.0 then
            local root = math.sqrt(discriminant)
            local firstProgress = (-coefficientB + root) / (2.0 * coefficientA)
            local secondProgress = (-coefficientB - root) / (2.0 * coefficientA)
            if firstProgress > 0.0 and firstProgress < 1.0 then
                progressValues[#progressValues + 1] = firstProgress
            end
            if secondProgress > 0.0 and secondProgress < 1.0 then
                progressValues[#progressValues + 1] = secondProgress
            end
        end
    end
end

function drawingPathMethods:bounds()
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    local commands = parseDrawingPath(path)
    if #commands == 0 then
        return nil
    end
    -- As in the plugin's Skia path, whose bounds leave out a trailing move only when every segment is a line.
    local lastCounted = #commands
    if commands[#commands].command == "move" then
        local hasLine, hasCurve = false, false
        for _, command in ipairs(commands) do
            hasLine = hasLine or command.command == "line"
            hasCurve = hasCurve or command.command == "quad" or command.command == "cubic"
        end
        if hasLine and not hasCurve then
            lastCounted = #commands - 1
        end
    end
    local bounds = { math.huge, math.huge, -math.huge, -math.huge }
    local currentX, currentY = 0.0, 0.0
    local contourX, contourY = 0.0, 0.0
    for commandIndex = 1, lastCounted do
        local command = commands[commandIndex]
        local values = command.values
        if command.command == "move" then
            currentX, currentY = values[1], values[2]
            contourX, contourY = currentX, currentY
            includeBoundsPoint(bounds, currentX, currentY)
        elseif command.command == "line" then
            includeBoundsPoint(bounds, currentX, currentY)
            currentX, currentY = values[1], values[2]
            includeBoundsPoint(bounds, currentX, currentY)
        elseif command.command == "quad" then
            local controlX, controlY, endX, endY = values[1], values[2], values[3], values[4]
            local progressValues = { 0.0, 1.0 }
            addQuadraticExtrema(progressValues, currentX, controlX, endX)
            addQuadraticExtrema(progressValues, currentY, controlY, endY)
            for _, progress in ipairs(progressValues) do
                includeBoundsPoint(bounds,
                    quadraticValue(currentX, controlX, endX, progress),
                    quadraticValue(currentY, controlY, endY, progress))
            end
            currentX, currentY = endX, endY
        elseif command.command == "cubic" then
            local firstControlX, firstControlY = values[1], values[2]
            local secondControlX, secondControlY = values[3], values[4]
            local endX, endY = values[5], values[6]
            local progressValues = { 0.0, 1.0 }
            addCubicExtrema(progressValues, currentX, firstControlX, secondControlX, endX)
            addCubicExtrema(progressValues, currentY, firstControlY, secondControlY, endY)
            for _, progress in ipairs(progressValues) do
                includeBoundsPoint(bounds,
                    cubicValue(currentX, firstControlX, secondControlX, endX, progress),
                    cubicValue(currentY, firstControlY, secondControlY, endY, progress))
            end
            currentX, currentY = endX, endY
        elseif command.command == "close" then
            includeBoundsPoint(bounds, currentX, currentY)
            includeBoundsPoint(bounds, contourX, contourY)
            currentX, currentY = contourX, contourY
        end
    end
    return bounds[1], bounds[2], bounds[3], bounds[4]
end

---@param callback function
function drawingPathMethods:map_points(callback)
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    requireWritableDrawingPath(path)
    assert(not path.__mapping_points, "path:map_points callback cannot modify the same path")
    assert(type(callback) == "function", "path:map_points expects a callback")
    local commands = parseDrawingPath(path)
    local kMaximumMappedPointsPerPath, kMaximumMappedPointsPerExecution = 4096, 16384
    local pointCount = 0
    for _, command in ipairs(commands) do
        pointCount = pointCount + #command.values / 2
    end
    assert(pointCount <= kMaximumMappedPointsPerPath,
        "path:map_points exceeds the maximum of 4096 points per path")
    assert(mappedPointsInExecution + pointCount <= kMaximumMappedPointsPerExecution,
        "path:map_points exceeds the maximum of 16384 points per script execution")
    mappedPointsInExecution = mappedPointsInExecution + pointCount

    local pointBacking = {}
    local pointView = setDrawingPathMetatable({}, {
        __index = pointBacking,
        __newindex = function()
            hostEnter()
            local hostCall <close> = hostScope
            error("path point fields are read-only", 2)
        end,
    })
    local contourIndex = 0
    local pointIndex = 0
    path.__mapping_points = true
    local succeeded, callbackError = pcall(function()
        for commandIndex, command in ipairs(commands) do
            if command.command == "move" then
                contourIndex = contourIndex + 1
            end
            for valueIndex = 1, #command.values, 2 do
                pointIndex = pointIndex + 1
                pointBacking.index = pointIndex
                pointBacking.command_index = commandIndex
                pointBacking.contour_index = contourIndex
                pointBacking.command = command.command
                if command.command == "quad" then
                    pointBacking.role = valueIndex == 1 and "control1" or "anchor"
                elseif command.command == "cubic" then
                    pointBacking.role = valueIndex == 1 and "control1" or
                        (valueIndex == 3 and "control2" or "anchor")
                else
                    pointBacking.role = "anchor"
                end
                local pointX, pointY = command.values[valueIndex], command.values[valueIndex + 1]
                -- The plugin calls the callback from C. The instructions this site runs before the callback
                -- starts and after it returns are given back.
                hostSuspend(5)
                local coordinateX, coordinateY = callback(pointX, pointY, pointView)
                hostResume(3)
                assert(finitePathCoordinate(coordinateX) and finitePathCoordinate(coordinateY),
                    "path:map_points callback must return two finite coordinates at point " .. pointIndex)
                command.values[valueIndex] = coordinateX
                command.values[valueIndex + 1] = coordinateY
            end
        end
    end)
    path.__mapping_points = false
    assert(succeeded, "path:map_points callback failed: " .. tostring(callbackError))
    serializeDrawingPath(path, commands)
    path.__modified = true
end

-- The drawing API takes path-space values, so a path still in a template's source units (units per em or a view
-- box) is rewritten in path space before they are appended.
local function rewriteInPathSpace(path)
    if path.__units_per_em ~= kNormalizedPathUnitsPerEm or path.__view_box ~= nil then
        serializeDrawingPath(path, parseDrawingPath(path))
    end
end

-- What each path call adds to the plugin's point count: a segment drawn with no open contour (on an empty path or
-- after a close) starts with a move of its own, a move right after a move replaces it, and a close adds none.
local kSegmentPoints = { L = 1, Q = 2, C = 3 }

local function appendDrawingPathCommand(path, command, ...)
    requireWritableDrawingPath(path)
    local appended = { command }
    for _, value in ipairs({ ... }) do
        assert(finitePathCoordinate(value),
            "path coordinate must be finite and within +/-10000000")
        appended[#appended + 1] = tostring(value)
    end
    ensurePathCounts(path)
    local lastVerb = path.__last_verb
    local implicitMove = lastVerb == nil or lastVerb == "close"
    local addedPoints = 0
    if command == "M" then
        addedPoints = lastVerb == "move" and 0 or 1
    elseif command ~= "Z" then
        addedPoints = kSegmentPoints[command] + (implicitMove and 1 or 0)
    end
    assert(path.__points + addedPoints <= kMaximumVerticesPerPath, kMaximumVerticesMessage)
    rewriteInPathSpace(path)
    -- The plugin ignores a close on an empty path, so the data stays empty for what follows.
    if not (command == "Z" and lastVerb == nil) then
        -- The plugin starts a segment on an empty path at the origin; the move is written out so that the parser
        -- and the renderer start there too.
        if command ~= "M" and lastVerb == nil then
            appendPathFragment(path, "M 0 0")
        end
        appendPathFragment(path, table.concat(appended, " "))
        path.__points = path.__points + addedPoints
        path.__last_verb = command == "M" and "move" or (command == "Z" and "close" or "other")
    end
    path.__modified = true
end

---@param source MtDrawingPath
function drawingPathMethods:assign(source)
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    requireWritableDrawingPath(path)
    local sourceState = pathStates[source]
    assert(sourceState ~= nil, "path:assign expects MtDrawingPath")
    ensurePathCounts(sourceState)
    setPathSvg(path, sourceState.svg, sourceState.__points, sourceState.__last_verb)
    path.__units_per_em = sourceState.__units_per_em
    path.__em_scale = sourceState.__em_scale
    path.__view_box = sourceState.__view_box
    path.__modified = true
end

---@param source string
function drawingPathMethods:set_svg(source)
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    requireWritableDrawingPath(path)
    assert(type(source) == "string", "path:set_svg expects SVG path data")
    -- Parsed before anything changes, so invalid data leaves the path as it was.
    setPathSvg(path, receivedSvg("path:set_svg",
        { svg = source, __units_per_em = kNormalizedPathUnitsPerEm, __em_scale = 1.0 }))
    path.__units_per_em = kNormalizedPathUnitsPerEm
    path.__em_scale = 1.0
    path.__view_box = nil
    path.__modified = true
end

function drawingPathMethods:clear()
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    requireWritableDrawingPath(path)
    setPathSvg(path, "", 0, nil)
    path.__units_per_em = kNormalizedPathUnitsPerEm
    path.__em_scale = 1.0
    path.__view_box = nil
    path.__modified = true
end

---@param coordinateX number
---@param coordinateY number
function drawingPathMethods:move_to(coordinateX, coordinateY)
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    appendDrawingPathCommand(path, "M", coordinateX, coordinateY)
end

---@param coordinateX number
---@param coordinateY number
function drawingPathMethods:line_to(coordinateX, coordinateY)
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    appendDrawingPathCommand(path, "L", coordinateX, coordinateY)
end

---@param controlX number
---@param controlY number
---@param endX number
---@param endY number
function drawingPathMethods:quad_to(controlX, controlY, endX, endY)
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    appendDrawingPathCommand(path, "Q", controlX, controlY, endX, endY)
end

---@param firstControlX number
---@param firstControlY number
---@param secondControlX number
---@param secondControlY number
---@param endX number
---@param endY number
function drawingPathMethods:cubic_to(firstControlX, firstControlY, secondControlX, secondControlY, endX, endY)
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    appendDrawingPathCommand(path, "C", firstControlX, firstControlY, secondControlX, secondControlY, endX, endY)
end

function drawingPathMethods:close()
    hostEnter()
    local hostCall <close> = hostScope
    local path = stateOf(self)
    appendDrawingPathCommand(path, "Z")
end

-- The shared shape methods (prelude.lua) read only the keys they know and accept numeric strings, as the
-- plugin does. The simulator refuses both before calling them, with the class check of the generated
-- diagnostics (the option classes in prelude.lua), so a script that passes here also runs in the plugin.
-- Geometry and the remaining messages come from the shared methods.
(function()
    local kShapeCheckOutsideInstructions = 4
    local kShapeMethodOptions = {
        add_rect = "MtRectPathOptions",
        add_circle = "MtCirclePathOptions",
        add_ring = "MtRingPathOptions",
        add_sector = "MtSectorPathOptions",
    }
    -- The diagnostics chunk loads after this one and puts its checker in the same table. The tail call into the
    -- shared method follows the host scope, so the instructions it takes are given back with the scope.
    local internalApi = __mtInternal
    local checkScope = internalApi.makeHostScope(kShapeCheckOutsideInstructions)
    for methodName, optionsType in pairs(kShapeMethodOptions) do
        local shared = __mtPathShapeMethods[methodName]
        assert(type(shared) == "function", "the prelude did not provide path:" .. methodName)
        local apiName = "path:" .. methodName
        drawingPathMethods[methodName] = function(self, options)
            do
                hostEnter()
                local hostCall <close> = checkScope
                requireWritableDrawingPath(stateOf(self))
                internalApi.checkArgument(apiName, "options", optionsType, options)
            end
            return shared(self, options)
        end
    end
    __mtPathShapeMethods = nil
end)()

---@param source string
---@param readOnly boolean|nil
---@return MtDrawingPath
-- Reached only through mt.svg_path, whose host scope keeps its frame, so level 3 is the script's call.
local function makeDrawingPath(source, readOnly, sourceOptions)
    assert(type(source) == "string", "SVG path data must be a string")
    local unitsPerEm = kNormalizedPathUnitsPerEm
    local emScale = 1.0
    local viewBox = nil
    if type(sourceOptions) == "number" then
        unitsPerEm = sourceOptions
    elseif type(sourceOptions) == "table" then
        for key in pairs(sourceOptions) do
            if key == "units_per_em" then
                error("mt.svg_path: units_per_em is no longer accepted here; use em_scale (1.0 = one em)", 3)
            elseif key ~= "view_box" and key ~= "em_scale" then
                error("mt.svg_path: unknown option '" .. tostring(key) .. "' (expected view_box or em_scale)", 3)
            end
        end
        local sourceViewBox = sourceOptions.view_box
        if type(sourceViewBox) ~= "table" or #sourceViewBox ~= 4 then
            error("mt.svg_path: view_box must contain { min_x, min_y, width, height }", 3)
        end
        viewBox = {}
        for index = 1, 4 do
            local value = sourceViewBox[index]
            if type(value) ~= "number" or value ~= value or value == math.huge or value == -math.huge then
                error("mt.svg_path: view_box[" .. index .. "] must be a finite number; received " .. type(value), 3)
            end
            viewBox[index] = value
        end
        if viewBox[3] <= 0.0 or viewBox[4] <= 0.0 or
            viewBox[3] > kMaximumAbsoluteCoordinate or viewBox[4] > kMaximumAbsoluteCoordinate then
            error("mt.svg_path: view_box width and height must be finite positive numbers", 3)
        end
        if sourceOptions.em_scale ~= nil then
            emScale = sourceOptions.em_scale
            if type(emScale) ~= "number" or emScale <= 0.0 or emScale ~= emScale or
                emScale > kMaximumAbsoluteCoordinate then
                error("mt.svg_path: em_scale must be a finite positive number; received " .. type(emScale), 3)
            end
        end
    else
        assert(sourceOptions == nil, "expected source units per em or an SVG path options table")
    end
    assert(type(unitsPerEm) == "number" and unitsPerEm > 0.0 and
        unitsPerEm == unitsPerEm and unitsPerEm <= kMaximumAbsoluteCoordinate,
        "source units per em must be a finite positive number")
    local state = {
        svg = source,
        __read_only = readOnly == true,
        __units_per_em = unitsPerEm,
        __em_scale = emScale,
        __view_box = viewBox,
    }
    setPathSvg(state, receivedSvg("mt.svg_path", state))
    setDrawingPathMetatable(state, pathStateMetatable)
    local path = setDrawingPathMetatable({}, drawingPathMetatable)
    pathStates[path] = state
    return path
end

---Compile SVG path data into an immutable drawing-path template.
---@param source string
---@param sourceOptions number|table|nil
---@return MtDrawingPath
function mt.svg_path(source, sourceOptions)
    hostEnter()
    local hostCall <close> = hostScope
    return makeDrawingPath(source, true, sourceOptions)
end

---Create an empty mutable drawing path.
---@return MtDrawingPath
function mt.drawing_path()
    hostEnter()
    local hostCall <close> = hostScope
    return makeDrawingPath("", false, nil)
end

---Host-only: the state behind a path (svg, units per em, em scale, view box, edit flags), or nil.
---@param path any
---@return table|nil
function __mtPathState(path)
    return pathStates[path]
end

function mt.__reset_path_point_budget()
    mappedPointsInExecution = 0
end
