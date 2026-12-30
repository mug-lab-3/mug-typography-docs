Target API level: **18**. Lua 5.4 for the Mug Typography plugin. For a plugin below this level (it reports `Needs API N (this build: M)`), use the `lua_api_for_ai.md` bundled with that plugin; do not lower `@api_level` instead.

## 0. Reference lookup

Read Essential contract before generating any script, then the sections and
exact API entries the script uses.

Lookup order:

1. `ctx` reference (Section 13): field types, units, neutral values, axis directions, reference points, and `[R:... W:...]` callback access phases.
2. `mt.*` utility reference (Section 14): signatures and purposes for selecting a function.
3. `mt.*` full reference (Section 15): argument types, units, defaults, permitted enum values, return shapes, and error conditions. Search the API name or jump to its `#### ` heading.

Lookup rules:

1. Read the exact entry instead of guessing enum values, optional defaults, or table shapes, and do not swap in another API to avoid a lookup. Facts absent from this reference are unknown.
2. Precedence: per-field metadata governs field access and units; full function entries govern arguments; the prose governs cross-field behavior and generation policy. Follow that order when statements disagree, and report the disagreement alongside the script.
3. This file is self-contained; ordinary generation needs no companion attachment.
4. When distribution samples are available, imitate the structure of a nearby one: `samples/reference/` shows individual concepts, `samples/showcase/` complete effects.

## 1. Essential contract

Runtime requirements:

1. Compute each frame from current inputs alone. `ctx` is rebuilt from Inspector values every frame, and frames may be evaluated out of order, so cross-frame accumulation (`x = x + 1`) is invalid. File-scope locals may only pass freshly recomputed values between callbacks within the same frame.
2. Write each field only in its `W:` phase: `OnPreLayout` for `ctx.global`, `ctx.camera`, `ctx.glyphs:declare`, `ctx.glyphs:set_font_by_range` / `ctx.glyphs:set_font_by_text`, and `ctx.shapes:declare` / `ctx.cameras:declare`; `OnLayout` for `ctx.camera`, `ctx.chars[i]`, `ctx.parts[i]`, `ctx.shapes[i]` (including its `path`), `ctx.cameras[i]`, `ctx.bounding_box`, `ctx.output`, and `ctx.masks:clip` / `ctx.masks:cutout`; `OnPath` for `part.path` obtained from `ctx.paths` and `ctx.masks:clip` / `ctx.masks:cutout`. Writing outside a `W:` phase raises an error. Counts (`ctx.char_count`, `ctx.part_count`, `ctx.shape_count`) exist only after layout (`OnLayout` / `OnPath`); array indexes start at 1.
3. Keep positions, displacements, and lengths distinct. `offset_*` and `pivot_*` have zero displacement at `0.5`, so `0.0` is a displacement of `-0.5` (half a canvas down/left), not the origin; canvas positions (`ctx.global.position_x` / `position_y`, `ctx.camera.target_x` / `target_y`) have their center at `0.5`. Shadow distance and blur lengths use em (`1.0` = one font size); bounding-box lengths use font-size percent (`100.0` = one font size).
4. Placement coordinates and offsets are Y-up; drawing paths (`MtDrawingPath`) are Y-down. 2D angles are clockwise-positive (`shadow.angle = 90` points down); negate angles taken from the counterclockwise math convention, and build vectors from an angle with `mt.polar_offset_2d`. Convert equally scaled Y-up vectors to rotation with `mt.direction_to_rotation_2d(dx, dy)`; for width/height normalized deltas use `mt.direction_to_rotation_2d(dx, dy, ctx.canvas.aspect_ratio)`. Measured post-global coordinates (`mt.layout.measure_bounds_2d`, `mt.layout.get_canvas_position_2d`) go through `mt.layout.place_2d` / `mt.layout.canvas_to_offset_2d` / `mt.layout.pivot_at_2d`, never directly into pre-global `offset_*`.
5. A style's `use` selects an override, not visibility. Set `use = true` in the same callback when supplying an individual `fill`, `stroke`, `shadow`, `texture`, or `blur`, and preserve inherited components via `mt.<group>.resolve` for partial changes. Subobject table assignments merge fields; omitted fields remain unchanged.
6. A callback error aborts the current frame and skips later callbacks. Earlier writes are not guaranteed to be rolled back, but the incomplete frame is never rendered.
7. `mt` and every table under it are read-only; keep your own helpers in locals. `pairs` / `next` on a `ctx` object list the fields readable in the current callback, in no guaranteed order. Paths (`MtDrawingPath`), masks, and `ctx.masks` expose only their methods: do not iterate them, read other fields, or branch on `type()` of them.
8. Numbers written to `ctx` must be finite: NaN or an infinity is an error. A finite number is held to its field's range when written and reads back held, as a float. Bounds not shown as `range=`, `min=`, or `max=`, and `ctx.global.margins` elements, are `-1000000..1000000`: an angle that keeps growing (`rotation = ctx.time * 360`) stops at 1000000. Number options of `mt.mask.from_path` (except `camera`), `mt.mask.linear`, and `mt.mask.radial` are held to the same range when passed, except that `width`, `inner_radius`, and `outer_radius` start at 0.

Default generation policy (explicit effect requirements may override it):

1. Compose animation over Inspector values: add deltas to position, offset, pivot, rotation, and depth (`z`); multiply scale, stretch, and opacity by factors. Copy originals before multiple writes that need the same baseline. Replace only what the effect drives; when enabling a feature, configure its related parameters, since inactive fields need not hold the effective inherited style.
2. Keep fixed-duration transitions in seconds (`mt.timeline.intro_outro_seconds`, `mt.timeline.remaining`); use clip fractions only for intentionally clip-proportional timing.
3. Preserve 3D projection. Set `ctx.output.force_disable_3d_projection` only for an explicit 2D-only request or an effect that requires 2D output; it overrides all Inspector and keyframed 3D values. Neutral 3D values or 2D-only motion are not reasons; leaving it `false` lets the user add 3D in the Inspector later.
4. Add material effects (`texture.type`) only when requested or required by the named material.

```lua
-- RIGHT: motion derived from ctx.time, composed over the current settings
ctx.global.rotation = ctx.global.rotation + ctx.time * 20.0   -- in OnPreLayout
character.offset_y = character.offset_y + math.sin(ctx.time) * 0.05
character.scale = character.scale * (1.0 + math.sin(ctx.time) * 0.1)
character.opacity = character.opacity * fade
character.fill.use = true
character.fill.color = mt.color.lerp_oklab(fromColor, toColor, t)

-- WRONG if cumulative motion was intended: this is always Inspector + 1
ctx.global.rotation = ctx.global.rotation + 1.0

-- WRONG if "no offset" was intended: shifts down half a canvas (neutral is 0.5)
character.offset_y = 0.0

-- WRONG: ignored because character.fill.use is false
character.fill.color = { r = 1.0, g = 0.2, b = 0.2, a = 1.0 }
```

## 2. Callbacks

All callbacks are optional. Keep values computed once at script load in top-level variables. When the canvas size changes, the script starts again from load: values kept from earlier frames, masks included, are gone, and an `mt.mask.from_elements` mask made again is made from the elements as they are then.

Every frame, in order:

1. `OnPreLayout(ctx)`:
   - Writes: `ctx.global`, `ctx.camera`, custom glyph declarations (`ctx.glyphs:declare`), per-character fonts (`ctx.glyphs:set_font_by_range`, `ctx.glyphs:set_font_by_text`), shape declarations (`ctx.shapes:declare`), shared camera declarations (`ctx.cameras:declare`).
   - Reads: `ctx.time`, `ctx.frame`, `ctx.fps`, `ctx.canvas`, `ctx.fonts`, `ctx.timeline`, `ctx.meta`, `ctx.inputs`, `ctx.global`, `ctx.camera`.
   - Unavailable: `ctx.char_count`, `ctx.part_count`, `ctx.shape_count`, `ctx.chars`, `ctx.parts`, `ctx.font`, `ctx.bounding_box`, `ctx.output`, `ctx.paths`, `ctx.masks`.
   - On error: frame aborted; `OnLayout` and `OnPath` skipped.
2. Layout generation (engine internal):
   - Text is shaped and laid out using finalized `ctx.global` and `ctx.glyphs`. Character, part, and shape counts (`ctx.char_count`, `ctx.part_count`, `ctx.shape_count`) and font metrics (`ctx.font`) become final here.
3. `OnLayout(ctx)`:
   - Writes: `ctx.camera`, `ctx.chars[i]`, `ctx.parts[i]`, `ctx.shapes[i]` (including in-place edits on `ctx.shapes[i].path`), `ctx.cameras[i]`, `ctx.bounding_box`, `ctx.output`, mask applications (`ctx.masks:clip` / `ctx.masks:cutout`).
   - Reads: all `OnPreLayout` readable fields (now read-only for `ctx.global`), plus `ctx.char_count`, `ctx.part_count`, `ctx.shape_count`, `ctx.font`, `ctx.chars[i]`, `ctx.parts[i]`, `ctx.shapes[i]`, `ctx.cameras[i]`, `ctx.bounding_box`, `ctx.output`.
   - On error: frame aborted; `OnPath` skipped.
4. `OnPath(ctx)`:
   - Writes: `part.path` on parts obtained lazily from `ctx.paths:part`, `ctx.paths:character`, `ctx.paths:shape`, or `ctx.paths:select`; mask applications (`ctx.masks:clip` / `ctx.masks:cutout`).
   - Reads: finalized layout and transform fields, plus `ctx.paths` (`ctx.cameras` and `ctx.shapes[i].path` are unavailable here).
   - On error: frame aborted.
5. Render.

Later callbacks read what earlier ones finalized but cannot write it back: `ctx.global` is read-only in `OnLayout` and `OnPath`, and `ctx.camera` is read-only in `OnPath`. Do not keep `ctx` or anything in it for another callback: writing to it there is an error. A camera written in `OnLayout` is the one the frame is projected with and the one `OnPath` reads. The per-field `[R:... W:...]` markers in the `ctx` reference are authoritative. Iterate with `ctx.char_count` / `ctx.part_count` (or `mt.each_char` / `mt.each_part`); never assume a fixed character count, part count, or glyph shape.

### Passing values between callbacks

Use a file-scope local only for a value a later callback can no longer read, such as an Inspector value that `OnPreLayout` replaces. Overwrite it from current inputs every frame before reading it. Values readable in every phase, such as `ctx.inputs`, are read directly where they are used.

```lua
local scaleKnob = 1.0

function OnPreLayout(ctx)
    scaleKnob = math.max(ctx.global.scale, 0.05)   -- overwritten every frame
    ctx.global.scale = 1.0
end

function OnLayout(ctx)
    local travel = 0.07 * scaleKnob
    for index = 1, ctx.char_count do
        local character = ctx.chars[index]
        character.offset_y = character.offset_y + travel
    end
end
```

### Morph execution

`ctx.global.morph` starts each frame from the Inspector Morph values, and `OnPreLayout` can write `enabled`, `to_text`, `progress` (clamped to `0..1`), `part_area_matching`, and `same_glyph_priority`; the start text is `ctx.global.text`.

- `OnPreLayout` runs once per frame (`ctx.global.morph.side` is `nil` there).
- When `enabled == false`, `OnLayout` and `OnPath` run once with `ctx.global.morph.side == "from"` regardless of `progress`.
- When `enabled == true` and `progress <= 0`, `OnLayout` and `OnPath` run once for the start text (`side == "from"`). When `progress >= 1`, they run once for the end text (`side == "to"`), with `ctx.global.text` reflecting `to_text`.
- When `enabled == true` and `0 < progress < 1`, `OnLayout` and `OnPath` run twice per frame: first for `"from"`, then for `"to"` (with `ctx.global.text` reflecting `to_text`), and the two outputs are blended by `progress`. Any file-scope variable mutated inside `OnLayout` / `OnPath` therefore runs twice in a mid-morph frame.
- Writing `enabled = true` without setting `to_text` morphs into the Inspector's To Text, which is often empty (causing characters to shrink away).

## 3. Inspector composition and style inheritance

### Respect the Inspector

Inspector-backed fields start each frame at the user's Inspector values; script-only overrides start unused. Write what the animation drives and read what it only needs: a field assigned a constant every frame is a control taken from the user.

```lua
-- WRONG: the Inspector's gradient color no longer does anything
ctx.global.gradient.end_color = { r = 1.0, g = 0.46, b = 0.14, a = 1.0 }

-- CORRECT: animate the position, read the color the user chose
ctx.global.gradient.start_position = heatEdge
local glowColor = ctx.global.gradient.end_color
```

`ctx.global.fill.color`, `ctx.global.gradient.end_color`, and `mt.color.resolve_fill` report resolved values, so build on the user's palette instead of restating a literal. Nudge values relative to the current one: `ctx.global.tracking = ctx.global.tracking - strain * 0.05`.

### Style tiers and overrides

`fill`, `stroke`, `shadow`, `texture`, and `blur` resolve in three tiers:

1. `global`: finalized in `OnPreLayout` (`ctx.global.*`).
2. `character`: `character.<style>.use == true` takes the character value; otherwise inherits `global`.
3. `part`: `part.<style>.use == true` takes the part value; otherwise inherits the resolved `character` tier.

Shapes (`ctx.shapes[i]`) inherit `fill`, `stroke`, `shadow`, `texture`, and `blur` from `ctx.global.*` and override with `shape.<style>.use = true` in `OnLayout`. Shapes do **not** inherit `ctx.global.gradient`; each shape has its own `shape.gradient` (reset to `color_space = "none"` every frame).

Opacity multiplies across tiers without a `use` flag: `global.opacity * character.opacity * part.opacity` (for shapes: `global.opacity * shape.opacity`). Each part is drawn on its own, so where a glyph's contours overlap, translucent text shows the overlap more opaque; set `ctx.global.single_part_glyph = true` for fades that do not move parts individually. Transform fields (`offset_*`, `pivot_*`, `scale`, `stretch_*`, `rotation`, `z`, `yaw`, `pitch`) also have no `use` flag and always compose across tiers.

An individual style has no effect while `use` is `false`; set `use = true` and the style fields in the same callback (`ctx.global.blur` and `ctx.global.texture` have no `use` field, and writing `.use` on `ctx.global` raises an error):

```lua
character.fill.use = true
character.fill.color = mt.color.from_okhsv(index / ctx.char_count, 0.8, 1.0)
```

Style inheritance and partial-override rules:

- `gradient`: `ctx.global.gradient.color_space ~= "none"` fills only text regions where both character and part `fill.use` are `false`. Setting `fill.use = true` on a character or part replaces the gradient on that element with its solid `fill.color`.
- `ctx.global.fill.transparent`: when `true`, hides the inherited fill (including shape gradients when `shape.fill.use == false`) and removes it from the shadow's silhouette, so the shadow comes from the stroke alone. Characters, parts, and shapes with `fill.use = true` still draw their individual fill and cast its shadow.
- Script-only fields (no Inspector parameter group backs them) start every frame as follows unless set in `OnLayout`:
  - `part.stroke`, `part.shadow`, and character/part/shape `texture` and `blur` start with `use = false`, holding the Global values as `OnPreLayout` left them (including `blur.keep_sharp`).
  - `character.shadow.blur_x`, `blur_y`, and `glow` start from Global shadow blur/glow.
  - `part.yaw` and `part.pitch` start at `0`.
  - Shapes have no per-shape Inspector slots: `shape.fill` starts at white, `shape.stroke` at width `0` / default stroke colors, `shape.shadow` at default shadow color with Global blur/glow (all with `use = false`), `shape.opacity` at `1.0`, and `shape.z_index` at `0`.
- `shadow.use`: switches shadow `color`, `blur_x`, `blur_y`, and `glow` together as one bundle, and casts a shadow on that element even while `ctx.global.shadow.enabled` is `false`. `distance` and `angle` exist only on `ctx.global.shadow`.
- `blur.use`: switches text blur `amount_x`, `amount_y`, `glow`, and `keep_sharp` together, independently of `shadow.use`. Text `blur` blurs the glyph body (fill, gradient, texture, stroke) and never blurs the shadow.
- `stroke.use`: switches `width`, `gap`, `color`, `outer_width`, and `outer_color` together. `order`, `join`, and `miter_limit` exist only on `ctx.global.stroke`. `outer_width` draws an outer stroke band whenever `outer_width > 0`, even if inner `width == 0`.
- Partial overrides with `mt.<group>.resolve`: `mt.color.resolve_fill`, `mt.shadow.resolve`, `mt.blur.resolve`, `mt.stroke.resolve`, and `mt.texture.resolve` return the effective resolved style for a character or part (`{ level = "global" | "character" | "part" }` stops inheritance at that tier). To change only one field of a multi-field bundle while preserving inherited values, resolve the parent tier, set `use = true`, and write back the resolved table with the modified field:

```lua
local inheritedShadow = mt.shadow.resolve(ctx, character, { level = "global" })
character.shadow = {
    use = true,
    color = inheritedShadow.color,
    blur_x = inheritedShadow.blur_x,
    blur_y = inheritedShadow.blur_y,
    glow = 0.5,
}
```

Assigning a table to any subobject (`ctx.global.shadow`, `character.fill`, `character.stroke`, `character.shadow`, `character.texture`, `character.blur`, etc.) merges per field; omitted fields remain unchanged:

```lua
ctx.global.shadow = { enabled = true, distance = 0.12 }   -- other shadow fields unchanged
```

### Glow (shadow and text)

`shadow.glow` and `blur.glow` are unitless strengths in `0..10` (clamped on write; `0` = no glow). Both lift a blurred result into a glow using the same formula:

- Gain is `1 + 10 * glow` multiplied into RGBA and clamped at `1.0` per channel (`0.1` -> `2x`, `0.5` -> `6x`, `1.0` -> `11x`). Raising `glow` widens the bright region as well as brightening it, and channels that saturate first push the core toward white.
- Both act only while blurred: if both blur axes are `0` (or quantize to `0` at `sigma < 0.125 px`, since blur sigma quantizes to the nearest `0.25 px`), `glow` changes nothing.
- `shadow.glow`: part of the shadow pass (drawn under the text, follows `shadow.distance` / `angle`; set `distance = 0` to center it). Over a dark background with bold strokes (~`0.14 em`), `blur_x = blur_y = 0.06 em` with `glow = 0.2` (faint), `0.4` (clear), `0.8` (strong) reads cleanly; above `0.8` or wider blur floods counters such as the hole of an "o". It composites over the background rather than illuminating it, so light glow over a light background has little contrast.
- `blur.glow` and `blur.keep_sharp`: `blur.glow` turns the blurred text body into a self-luminous glow. Setting `blur.keep_sharp = true` draws the blurred, glowing light above shadows and the bounding box and underneath every character and shape body, keeping the letterforms crisp.

### Drawing notes

- Stroke bands: when inner `width > 0`, the inner stroke always clips the outer stroke (`outer_width`), even while the inner color is fully transparent, so `outer_width` sets only the thickness of the outer band.
- `stroke.order` on closed outlines (every glyph, and shape paths whose contours end in `Z` / `close()`): with `"fill_over_stroke"` and `"fill_over_stroke_per_character"` both strokes are drawn only outside the outline, whatever the fill's alpha and even with `ctx.global.fill.transparent = true`. For hollow text whose line runs along both sides of the edge, set `"stroke_over_fill"`.
- `stroke.order` on open shape paths (lines, curves, and contours that only return to their start without `Z`): the stroke is a plain line, drawn whole over the shape's own fill in every order. With `gap > 0` the fill is still drawn last. In a shape path with both closed and open contours, the order applies, and with the fill on top the strokes keep out of the closed contours only: an open line lying inside one is not drawn, so declare it as a shape of its own.
- `shadow.angle`: stays fixed on the canvas while the text is scaled, rotated, or projected.
- Blur amounts: a sigma that changes continuously over time can shimmer slightly because of `0.25 px` quantization.
- Bounding box: in 2D it follows Global rotation. In 3D its fill and border lie on the Global layout plane and receive the same near-camera depth protection as glyphs, margins and border outlines included.
- `ctx.global.v_align = "baseline"`: keeps the text from shifting vertically when its content changes.
- Color emoji: keep their own colors and take opacity, `blur` (including `keep_sharp`), deformation, 3D, and morph, but not fill color, stroke, or shadow. When `ctx.global.fill.transparent` is `true`, color emoji are hidden (even if `fill.use` is `true`); otherwise, when an individual `fill.use` is `true`, `fill.color.a` multiplies emoji opacity. With `ctx.global.emoji.use_outline = true` (and `use_custom_font = true`), emoji are drawn from the font's outlines and behave like ordinary characters, parts included.

## 4. Coordinates and transforms

Every numeric field in the `ctx` reference carries `unit=`, and where meaningful `neutral=`, `axis=`, its own bounds (`range=`, `min=`, `max=`), and `base=`.

Unit vocabulary:

- `canvas_ratio_position`: absolute canvas position; `0.5` = canvas center (`(0, 0)` is bottom-left, `(1, 1)` is top-right); X is normalized by canvas width, Y by canvas height (`axis=y_up`). Fields: `ctx.global.position_x` / `position_y`, `ctx.camera.target_x` / `target_y`, `ctx.cameras[i].target_x` / `target_y`, and `geometry.*` canvas coordinates (`canvas_origin_*`, `vertical_origin_*`, `bounds_center_*`, `canvas_center_*`).
- `canvas_ratio_displacement`: displacement from a reference point; `neutral=0.5` means zero displacement (`value - 0.5` is the signed displacement fraction of canvas width/height; Y is `axis=y_up`). Fields: `ctx.global.pivot_x` / `pivot_y`, and character/part/shape `offset_*` and `pivot_*`.
- `canvas_ratio_length`: signed or unsigned distance as a fraction of canvas width or height; `neutral=0.0` (no `0.5` bias). Fields: `ctx.font.em_size` / `ascent` / `descent` / `line_height`, `geometry.bounds_width` / `bounds_height` / `advance_*` / `local_center_*`, character/part/shape `z` and camera `target_z` (`axis=z_into_screen`, positive is deeper/away from camera), and camera `lens_shift_*`.
- `em`: `1.0` = one font size (`neutral=0.0`). Fields: `ctx.global.tracking`, `ctx.global.margins`, `ctx.global.emoji.offset_x` / `offset_y`, `stroke.width` / `gap` / `outer_width`, `shadow.distance` / `blur_x` / `blur_y`, and `blur.amount_x` / `amount_y`.
- `font_size_percent`: `100.0` = one font size (`px = value * fontSizePx / 100`). Fields: `ctx.bounding_box.width` / `margin_*` / `corner_radius` / `fill_offset_*` / `stroke_offset_*`.
- `multiplier`: scale factor where `neutral=1.0` leaves size unchanged. Fields: `ctx.global.line_spacing`, `scale`, `stretch_x`, `stretch_y`, `camera.zoom`, `camera.distance_scale`, `ctx.global.emoji.scale`, `ctx.global.stroke.miter_limit`.
- `unit_interval`: `0.0`-`1.0` normalized value (`opacity` has `neutral=1.0`; `progress`, `midpoint`, `write_on_start`, `write_on_end`, and `color` channels range `0.0`-`1.0`).
- `degrees`: angle in degrees (`neutral=0.0`). 2D rotations and angles are `axis=clockwise_positive`, except the camera's `roll` (`axis=camera_roll`: + leans the camera clockwise and turns the picture counterclockwise).
- `path_units`: normalized local outline coordinates where `1000` units = `1.0` em (`axis=y_down` for paths: positive X is right, positive Y is down).
- `font_design_units`: font-native design units (`ctx.font.units_per_em`, conversion factor only).
- `perspective_strength`: `0.0`-`5.0` camera perspective strength (`distancePx = f(perspective) * distance_scale * canvas.height`; larger = camera closer / stronger perspective).
- `gradient_position`: normalized gradient coordinate across the target bounding box (`0.0`-`1.0` spans edge to edge along `angle` for `linear`, center to edge for `radial`, one full turn from `angle` for `conic`, and box width/height for `center_x` / `center_y`).
- `ratio`: aspect ratio (`ctx.canvas.aspect_ratio = width / height`, `ctx.canvas.pixel_aspect_ratio`).
- `px`, `seconds`, `frames`, `fps`: literal physical/time units.
- `unitless`: dimensionless scalar (`ctx.inputs.numbers`, `z_index`, `shadow.glow`, `blur.glow`, `texture.p1`-`p5`).

### Length units

`shadow.distance`, `shadow.blur_x` / `blur_y`, and `blur.amount_x` / `amount_y` are in em, measured on each part, so they stay proportional to the glyph under scale, stretch, rotation, and perspective. `ctx.bounding_box.*` lengths are font-size percent (`px = value * fontSizePx / 100`).

```lua
ctx.global.shadow.distance = 0.12   -- RIGHT: 0.12 em (useful range 0.05-0.3)
ctx.global.shadow.distance = 12     -- WRONG: 12 em, twelve font sizes away
```

### Pivot reference points

A pivot is measured from the item's own reference point, never from the canvas, so never assign a `geometry.*` canvas coordinate to `pivot_*`:

- `ctx.global.pivot_x` / `pivot_y`: displacement from `ctx.global.position_x` / `position_y` (`0.5` = zero displacement).
- `character.pivot_*`: displacement from the character's natural ink-bounds center (`character.geometry.bounds_center_*`).
- `part.pivot_*`: displacement from the part's natural position (`part.geometry.canvas_center_*`).
- `ctx.shapes[i].pivot_x` / `pivot_y`: displacement from the shape position (the path origin).

To rotate or scale a character around an edge or baseline, either call `mt.layout.pivot_at_2d(ctx, character, anchor)` (which sets the pivot to a semantic anchor such as `"bottom"`, `"top"`, `"left"`, `"right"`, `"baseline"`, or `"typesetting_origin"` and compensates `offset_*` so the current pre-3D pose does not shift), or displace `pivot_*` manually from `0.5` by half its size (`bounds_width` / `bounds_height` share the pivot's canvas-normalized unit):

```lua
local geometry = character.geometry
character.pivot_y = 0.5 - geometry.bounds_height * 0.5   -- bottom edge
character.pivot_y = 0.5 + geometry.bounds_height * 0.5   -- top edge
character.pivot_x = 0.5 - geometry.bounds_width  * 0.5   -- left edge
```

```lua
-- WRONG: the pivot is dragged away from the part, so rotation orbits it
part.pivot_x = part.pivot_x + flight.x
part.pivot_y = part.pivot_y + flight.y
part.offset_x = part.offset_x + flight.x
part.offset_y = part.offset_y + flight.y

-- RIGHT: leave the pivot alone; the part turns about itself while it flies
part.offset_x = part.offset_x + flight.x
part.offset_y = part.offset_y + flight.y
part.rotation = part.rotation + flight.rotation
```

If something travels in a circle instead of a line or arc, check for a written pivot first.

### Transform composition order

Each level applies its fields to geometry in this order:

1. Subtract the pivot.
2. Apply `scale` and `stretch_*`.
3. Apply `pitch`, `yaw`, then `rotation`.
4. Add the pivot.
5. Add the offset (including `z`).
6. Add the natural position.

At the character level the natural bounds center is folded into the pivot term. The order is the same with or without 3D projection, and applies equally to shapes (nested inside any parent shapes). Levels nest outward (`part` inside `character` inside `global`; child shape inside parent shape), so each level's pivot and rotation apply to everything beneath it. Consequences:

- `offset_*` is outside the level's own rotation: it is never rotated by that level's `rotation`, and the pivot travels with the item, so moving an item never requires touching its pivot.
- `pivot_*` matters only when non-neutral: at `0.5` the subtraction and addition cancel and the item rotates and scales about itself; otherwise the pivot is a lever arm for every rotation and scale at that level.
- `scale` and `stretch_*` are inside the rotation: they act along the item's own local axes, not the canvas axes.
- `yaw` and `pitch` are inside `rotation`: they tilt the item about its own axes as `rotation` has turned them. To head an item one way and bank it about its own length, write both on the same item (`rotation` for heading, `yaw` or `pitch` for bank).
- `scale` reaches depth (`z`) as it does the plane; `stretch_*` acts across the plane only. An ancestor's `scale` (Global for characters, Global and character for parts, parent shapes for a shape) scales child `z` uniformly so everything under it scales as one solid (negative ancestor `scale` product flips `z`). Ancestor `stretch_*` scales `offset_*` but not `z`, so `stretch_* ~= 1` distorts a turned child.
- Changing a pivot when rotation or scale is non-neutral shifts the item: call `mt.layout.pivot_at_2d(ctx, item, anchor)` to move a character/part pivot while compensating `offset_*` to preserve its current pose.

### Measure layout and coordinate spaces

Inspector `ctx.global.scale`, `tracking`, `line_spacing`, `h_align` / `v_align`, and `margins` move glyphs before `OnLayout` runs. Place, align, and space characters from measurements (`mt.layout.measure_bounds_2d`, `geometry.*`, and canvas-normalized `ctx.font.em_size` / `ascent` / `descent` / `line_height`), rather than fixed canvas fractions (`ctx.font.units_per_em` is a font design-unit conversion factor, not a canvas distance).

Distinguish pre-global and post-global coordinate spaces:

- Pre-global space (before `ctx.global` scale, stretch, rotation, and position): `character.geometry.*`, `part.geometry.*`, `ctx.font.*`, and `character.offset_*` / `part.offset_*`. Pre-global deltas (such as `ctx.font.line_height` or `character.geometry.advance_x`) can be added directly to `offset_*`; `ctx.global.scale` and `ctx.global.rotation` then transform them automatically (multiply by `ctx.global.stretch_x` / `stretch_y` only if you want to follow global stretch).
- Post-global space (after the complete `global` -> `character` -> `part` 2D hierarchy, before 3D projection and deformation): `mt.layout.measure_bounds_2d` and `mt.layout.get_canvas_position_2d`. Never write a post-global delta directly into `offset_*` (it would be scaled and rotated a second time by `ctx.global`). Always apply post-global positions through `mt.layout.place_2d(ctx, item, canvasX, canvasY)` or `mt.layout.canvas_to_offset_2d(ctx, item, canvasX, canvasY)`:

```lua
-- Align a run so its right edge lands on targetX.
local deltaX = targetX - mt.layout.measure_bounds_2d(ctx, run).right
for _, index in ipairs(run) do
    local item = ctx.chars[index]
    local canvasX, canvasY = mt.layout.get_canvas_position_2d(ctx, item)
    mt.layout.place_2d(ctx, item, canvasX + deltaX, canvasY)
end
```

When measuring text bounds to place a decoration or frame that should rotate together with `ctx.global.rotation`, pass `"before_global_rotation"` as the fourth argument (`mt.layout.measure_bounds_2d(ctx, targets, "character", "before_global_rotation")`), which removes `ctx.global.rotation` around the global position+pivot while keeping `ctx.global.scale` and `stretch_*`. To compare pre-global metrics (`geometry.*`, `ctx.font.*`) with `measure_bounds_2d`, multiply the pre-global values by `ctx.global.scale` (and `ctx.global.stretch_x` / `stretch_y`).

### Camera directions and 3D projection

Camera fields say where the camera goes; the picture moves the other way unless noted. This holds for `ctx.camera` and `ctx.cameras[i]` alike:

- `target_x` / `target_y`: + moves the camera right / up, so the picture moves left / down. Write an element's canvas position here to center that element.
- `target_z`: depth of the target in canvas heights (`0` = text plane). + moves the target and camera farther in along canvas depth (not along the view), so the text comes nearer. Write an element's `z` here (with its position in `target_x` / `target_y`) to center and orbit about it.
- `orbit_x` / `orbit_y`: orbit angles around the target (the camera keeps looking at the target; `_x` / `_y` are screen directions, not rotation axes). + `orbit_x` orbits right (camera faces left; right side of text comes nearer, same look as + `ctx.global.yaw`). + `orbit_y` orbits up (camera faces down; top of text comes nearer, same look as + `ctx.global.pitch`).
- `roll`: + rolls the camera clockwise, so the picture turns COUNTERCLOCKWISE (opposite of element/global `rotation`). Write a line's `rotation` here to show that line level; use a negative value to tilt the picture clockwise.
- `distance_scale`: distance multiplier (`1` = distance set by `perspective`; values `> 1` pull the camera farther away, `< 1` move it closer, without changing the lens). Things at the target appear at `zoom / distance_scale` of their size; pull back with `distance_scale`, magnify with `zoom`.
- `lens_shift_x` / `lens_shift_y`: reframe the shot without changing perspective (+ shifts the whole picture right / up).
- Camera helpers: write the camera before calling `mt.layout.face_camera`, `mt.layout.above_on_screen`, `mt.layout.screen_scale`, `mt.layout.canvas_to_screen`, or creating a mask in `OnLayout`. To turn an element toward the camera, call `mt.layout.face_camera` (pass a whole line as one list to keep its baseline) instead of copying camera angles by hand. `face_camera` orientation is exact only while all ancestors have `stretch_x = stretch_y = 1` (negative ancestor `scale` product keeps its vertical flip); position is always exact.
- Flat fallback: while the text is not projected (a preset without 3D, or `ctx.output.force_disable_3d_projection`), these helpers answer for the flat picture regardless of camera values (`canvas_to_screen` returns the point unchanged, `screen_scale` returns `1`, `face_camera` sets `yaw` and `pitch` to `0`). A shape under a shared camera is projected in any case.

### Angles in detail

- `rotation` (2D, on `global`, `character`, `part`, `shape`): positive is clockwise (`90` turns what pointed up `+Y` to point right `+X`). Convert Y-up headings with `mt.direction_to_rotation_2d(dx, dy, aspectRatio?)`, or read clockwise headings directly from `mt.path.arc_length(...):at_distance(ratio)`.
- `mt.polar_offset_2d(angleDegrees, radius)`: takes a clockwise angle (`0` = right `+X`, `90` = down `-Y`, `-90` = up `+Y`) and returns `dx, dy` in Y-up canvas offset units, ready to add to `offset_x` / `offset_y`.
- Object `yaw` / `pitch` (`ctx.global`, `ctx.chars[i]`, `ctx.parts[i]`, `ctx.shapes[i]`): rotate the object about its own pivot. Positive `yaw` turns the right edge toward the viewer (`-Z`); positive `pitch` turns the top edge toward the viewer (`-Z`).
- `ctx.global.gradient.angle` and `ctx.global.shadow.angle`: `0` runs/casts right (`+X`), positive rotates clockwise (`90` = top-to-bottom / straight down, `-90` or `270` = bottom-to-top).

### Aspect ratio

Because X is normalized by canvas width and Y by canvas height, equal numeric deltas in X and Y are not equal pixel distances on a non-square canvas. For circular or radial falloffs use `mt.layout.radial_distance(ctx, x, y, centerX, centerY)`, which corrects for canvas aspect ratio. For manual directional math, multiply X differences by `ctx.canvas.aspect_ratio` (and `ctx.canvas.pixel_aspect_ratio` for non-square pixels), or divide X radius by `ctx.canvas.aspect_ratio` when laying out a circle in canvas coordinates.

### Reflow after character scaling

Changing `character.scale` or `character.stretch_*` does not update character advances, so scaled characters overlap or leave gaps. Call `mt.layout.flow_scaled(ctx, options?)` once, after the writes to scale, stretch, and rotation, instead of computing advances by hand. It adds to the offsets what the scales changed (offsets written before it are kept; a second call adds again), keeps the baseline and the line's alignment, and preserves shaped spacing, tracking, and margins. Pass `rotation = "2d"` (or `"3d"`) to make room for rotated characters.

```lua
function OnLayout(ctx)
    for index = 1, ctx.char_count do
        local character = ctx.chars[index]
        character.scale = character.scale * (0.8 + index * 0.05)
    end
    mt.layout.flow_scaled(ctx)   -- move the characters by what their sizes changed
end
```

## 5. Time and transitions

Timing selection guide:

- Fixed-duration intro and outro: `local intro, outro = mt.timeline.intro_outro_seconds(ctx, introSeconds, outroSeconds, fallbackDuration?)`. Returns `intro` (`0` -> `1` over the first `introSeconds`) and `outro` (`0` -> `1` over the last `outroSeconds`). Requested durations compress proportionally only when `introSeconds + outroSeconds` exceeds the clip duration.
- Remaining time until clip end: `mt.timeline.remaining(ctx, fallbackDuration?)` returns remaining seconds.
- Local time window: `mt.timeline.window_progress(ctx, startSeconds, durationSeconds)` returns clamped `0`-`1` linear progress inside `[startSeconds, startSeconds + durationSeconds]`. `mt.timeline.window_ctx(ctx, startSeconds, durationSeconds)` returns a derived `ctx` remapped to that window.
- Multi-stage sequential choreography: `mt.timeline.chain(ctx, initialValue, segments, options?)` evaluates pure-function stage segments sequentially (each segment receives `(segmentCtx, previousValue)` and can be `{ duration = ..., evaluate = function(segmentCtx, previousValue) ... end }` or `{ hold = "remaining" | seconds }`), passing each completed segment's final return value to the next.
- Piecewise keyframe curves: `mt.keyframes(keys, time)` interpolates numeric or linear-RGBA color keyframe tables `{ { t = 0.0, v = 0.0, ease = "out_cubic" }, { t = 1.0, v = 1.0 } }`.

### Filtered and staggered intro/outro

`mt.each_char(ctx, options?)` and `mt.each_part(ctx, options?)` supply filtering (`from`, `to`, `line`, plus `from_char`, `to_char` on `mt.each_part`), ordering (`order = "asc" | "desc" | "center" | "random"`, `seed`), and a reusable `info` table (`progress`, `n`, `count`, `first`, `last`, plus `char`, `char_index`, `index_in_char` on `mt.each_part`). Pass `info.progress` into `mt.stagger_progress(progress, info.progress, span)` (where `span` in `[0, 1)` controls overlap and guarantees every element finishes at `progress == 1.0`). For time-based stagger by index, use `mt.stagger(time, index, delay, duration)` or `mt.stagger_pattern(time, index, count, pattern, delay, duration, seed?)`. Seed random ordering or random stagger with `ctx.meta.instance_seed` so that the order differs from node to node instead of repeating:

```lua
local intro = mt.timeline.intro_outro_seconds(ctx, 0.5, 0.5)
local options = { order = "random", seed = ctx.meta.instance_seed }
for _, character, info in mt.each_char(ctx, options) do
    local p = mt.ease.out_cubic(mt.stagger_progress(intro, info.progress, 0.3))
    character.opacity = character.opacity * p
end
```

## 6. Colors, gradients and textures

A color is `{ r = 1.0, g = 0.5, b = 0.0, a = 1.0 }`, each component `0.0`-`1.0`. Partial assignment merges with the current value; unknown keys raise an error.

```lua
character.fill.color = { a = 0.5 }        -- keeps r/g/b, changes alpha only
character.fill.color.a = character.fill.color.a * 0.5
```

RGBA is the storage format. Calculate derived colors in the OKLab perceptual family:

- Blending two colors: `mt.color.lerp_oklab(from, to, t)` - perceptually uniform, no muddy midpoint.
- Hue travel / rainbow transitions: `mt.color.lerp_oklch(from, to, t, hueMethod?)` - shortest hue path by default; pass `"long"` as the 4th argument to travel the long way around the hue wheel (`lerp_oklab` may pass near the neutral axis).
- Per-character hue sequences: `mt.color.from_oklch(lightness, chroma, hue01, alpha?)` (`hue01` in `[0, 1)` turns, not degrees) or `mt.color.from_okhsl(hue01, saturation01, lightness01, alpha?)`.
- Modifying one perceptual component of an existing color: decompose with `mt.color.to_oklch(color)` / `to_okhsl(color)` / `to_oklab(color)`, adjust the field, and rebuild with `from_oklch` / `from_okhsl` / `from_oklab`.
- Lightness adjustments (tinting toward white or black): use `mt.color.from_okhsl` / `to_okhsl`, not OKHSV; use OKHSV only when HSV-like value semantics are wanted.
- `mt.color.lerp`: use only for exact linear sRGB channel interpolation or alpha-only changes (`mt.color.with_alpha(color, alpha)` copies a color with a new alpha).

```lua
character.fill.color = mt.color.lerp_oklab(fromColor, toColor, t)
character.fill.color = mt.color.lerp_oklch(redColor, blueColor, t)
```

### Gradient coordinates

`ctx.global.gradient.start_position` and `end_position` are ratios across the whole text's bounding box *after* 2D transforms (or fractions of a full turn when `type == "conic"`):

- `0.0` / `1.0` spans edge to edge (`linear`), center to edge (`radial`), or the full 360 degrees (`conic`). Defaults are `0.2` / `0.8`; set `start_position = 0` and `end_position = 1` for a full-turn `conic` sweep or edge-to-edge `stops`.
- `type`, `radial_fit`, `center_x`, `center_y`, and `stops` are script-only (no Inspector controls; they reset to defaults each frame):
  - `type`: `"linear"` (default, along `angle`), `"radial"` (`center_x` / `center_y` default `0.5`, Y-up; `radial_fit`: `"ellipse"` default or `"circle"` using half the longer side), or `"conic"` (clockwise sweep starting at `angle`, hard edge at `angle` unless first and last stops share a color).
  - `stops` (default `nil`): array of 2-128 `{ t = number, v = { r, g, b, a? } }` with non-decreasing `t` (values outside `0..1` are interpolated at `0` and `1`; coincident `t` makes a hard edge; `ease` is not supported); replaces start color, `end_color`, and `midpoint` within `[start_position, end_position]`, and `mt.color.resolve_fill` returns `stops[1].v`. Read-only on readback (reassign the whole array); assign `nil` to return to two-color mode.
- Without `stops`, `ctx.global.fill.color` sits at `start_position` and `ctx.global.gradient.end_color` at `end_position`; `start_position > end_position` reverses the ramp in all types.
- Under 3D projection, the bounding box is measured without 3D-only values (character, part, and Global `yaw`, `pitch`, `z`) or the camera, so moving one character in 3D does not shift other characters' colors. The gradient tilts and turns with the text under `yaw`, `pitch`, and camera orbit/roll, and mirrors when seen from behind. As in 2D, `angle` stays aligned to the canvas axes under 2D rotation, so `rotation` moves text through the gradient.
- `ctx.global.gradient.color_space` values: `"none"`, `"oklab"`, `"oklch_short"`, `"oklch_long"`, `"okhsl"`, `"okhsv"`, `"linear_rgb"` (`"srgb"` is accepted as `"linear_rgb"`).

### Textures

A texture states what the letters are made of. **Choose one only when the user asked for that look or named a material**; a request to move, time, or arrange text is not a reason to add one. `"none"` is the default and is usually right.

`texture.p1`-`p5` change meaning with `texture.type`. `p1`-`p3` are `0`-`1` (clamped when drawn); unless marked, `p4` is the light angle in degrees on screen (`0` upper left and clockwise, except `metallic_2` `0` straight up and `glitter` / `prism_foil` `0` right) and angles wrap. Patterns do not move with time: animate the angle marked as looping. `p5` is read only where listed. Counts and sizes are measured across `0.75 em` (a shape's longer side) on a ratio scale, written `0->a, 0.5->b, 1->c`. `color` means `texture.color`; where not listed it tints the light added on top of the fill (white = untinted).

- `water_droplet`: `p1` thickness, `p2` roundness, `p3` gloss.
- `air_cushion`: `p1` inflation, `p2` seal width, `p3` wrinkles.
- `glitter`: `p1` flake size (`0` none), `p2` share of flakes that glint white, `p3` flake amount (`0` none). `color` = base color; flake hues spread around it.
- `iridescent`: `p1` film thickness, `p2` hue range, `p3` strength, `p5` film variation (`0` even, `1` swirling patches). Ignores `color`.
- `faceted` (carved stone): `p1` curve fineness (`0` coarse; from `0.7` curves blend smooth; `1` ridges only), `p2` bevel depth, `p3` polish.
- `stained_glass`: `p1` piece size (relative to untransformed character), `p2` lead width (`0` none), `p3` hue range around fill, `p4` glow `0`-`1` (`0.5` plain, higher emits, **lower darkens**). `color` = lead.
- `metallic` (brushed): `p1` polish (`0` matte, `1` mirror), `p2` relief, `p3` reflection contrast, `p5` hairline angle (`0` = part x axis). **Fill = metal color**; `color` = light.
- `metallic_2` (chrome): `p1` polish, `p2` relief, `p3` exposure (`0.5` standard). **Fill = metal color** (gold `#D4AF37`, silver `#C0C0C0`, copper `#B87333`); `color` tints only bright reflections.
- `stripe`: `p1` count (`0->0.375, 0.5->5, 1->60`), `p2` width as share of period, `p3` strength (`0` fill only, `1` full color), `p4` stripe angle. `color` = stripes.
- `colored_pencil`: fill = pencil, `color` = paper showing through as scratches. `p1` density (`0` none, `0.5->62` rows, `1->240`), `p2` scratch length (`0` half, `1` double), `p3` light amount (bare band on lit edges; `0` ignores light), `p4` stroke angle, `p5` light direction on screen (`0` upper left, clockwise: `90` upper right, `180` lower right, `270` lower left).
- `halftone` / `halftone_diamond`: `p1` dot count (`0->1, 0.5->6.3, 1->40`), `p2` dot size (`0` none; dots touch at ~`0.83` for `halftone`, ~`0.67` for `halftone_diamond`), `p3` fade (`0` uniform, `1` shrinks to nothing), `p4` grid angle (`0` diamond lattice / upright squares, `45` square grid), `p5` fade direction (`0` thickens downward, each `90` turns clockwise). `color` = dots.
- `prism_foil` (holographic sticker; replaces fill with silver tiles): `p1` tile side (`0->0.05, 0.5->0.45, 1->3` times), `p2` hue range (`0` plain silver), `p3` strength (`0` fill only, about `0.63` full foil, higher widens glare), `p4` light angle on screen (does not turn with part), `p5` tile grid angle (`0` = part x axis). `color` = silver tint.
- `neon_contour` (glowing lines that follow the outline inwards; the rest of the fill turns nearly black): `p1` line spacing, not a count (`0->0.048 em, 0.5->0.024 em, 1->0.012 em`), `p2` line width (`0` no lines, glow only), `p3` glow (`0` lines only), `p4` hue turn towards the inside `0`-`1` (`0` one hue), `p5` phase (degrees; loops, one line spacing inwards per turn). **Fill = light color**, so give it a vivid one; `color` = line cores.
- `liquid_marble` (inks stirred together): `p1` pattern size, `p2` swirl (`0` plain blobs), `p3` veins (`0` none), `p4` flow (degrees; loops). Fill = main ink, which its deeper and neighboring hues join; `color` = second ink. White or gray fill leaves only shades of gray and `color`.
- `caustics` (light on a pool floor): `p1` pattern size, `p2` sharpness, `p3` brightness (`0` no light), `p4` flow (degrees; loops). Fill = water; `color` = light.
- `magma` (dark rock with lava in its cracks; the outline is chipped): `p1` plate size, `p2` crack width, `p3` heat (`0` cold rock, `1` mostly molten), `p4` flow (degrees; loops), `p5` light angle. **Fill = lava**, so give it a vivid red or orange; `color` = rock tint.
- `embroidery` (badge of slanted stitches with a border): `p1` thread width, `p2` border width (`0` none), `p3` sheen, `p4` light angle, `p5` stitch angle (`0` rising to the right, `45` along the part's x axis). Fill = stitches; `color` = border thread.
- `opal` (glossy drops with flashing patches): `p1` patch size, `p2` depth of the patches below the surface (they shift further as the part tilts), `p3` hue range (`0` one hue), `p4` corner roundness `0`-`1` (`0` outline unchanged), `p5` light angle. Fill = body; `color` = gloss.
- `pixel_art` (retro game dots; fill, strokes and shadows all follow the dots): `p1` dot size (`0->48, 0.5->24, 1->12` dots per em), `p2` shading (`0` flat), `p3` dither towards the bottom (`0` none), `p4` weight `0`-`1` (`0.5` original thickness, lower thinner), `p5` dark outline (`0` none, up to `0.5` one dot, above two). Fill = dots; `color` = lit edge.
- `resin_charm` (glossy rounded resin with layered hearts, stars and fine glitter inside): `p1` charm size, `p2` charm and glitter amount (`0` resin only), `p3` hue range (`0` monochrome pearl), `p4` puffiness `0`-`1` (`0` flatter, `0.5` soft gloss, `1` high dome), `p5` light angle. Fill = resin body; `color` = gloss and sparkle.

Pattern angles (`stripe`, `colored_pencil`, `halftone`, `halftone_diamond` `p4`): `0` leans like a stripe rising to the right, `45` runs along the part's x axis, `135` along its y axis. Patterns sit on each part and move with it. On a character, part, or shape, set `texture.use = true` or the inherited texture stays.

## 7. Paths, text and drawing order

### Choosing between Characters, Parts, Custom Glyphs, and Shapes

Pick the visual element type that matches the role of the element:

1. `ctx.chars[i]` (Shaped text characters): created from `ctx.global.text` (up to `ctx.meta.limits.max_characters`). Participates in `ctx.global` transforms, `ctx.camera`, `mt.layout.*`, Write-On, Gradient, Bounding Box, Inspector Deform, and `ctx.output.manual_order_text`. Ignores `z_index`.
2. `ctx.parts[i]` (Sub-character glyph components): decomposed solid contours of each character (holes stay with their solid; up to `ctx.meta.limits.max_parts`). With `ctx.global.single_part_glyph = true`, each non-empty character becomes one part (spaces still have 0 parts). Nested inside `ctx.chars[part.character_index]`; reached via `mt.each_part` in `OnLayout` and `ctx.paths` in `OnPath`.
3. `ctx.glyphs:declare` (Custom inline glyphs): declared in `OnPreLayout` and inserted into `ctx.global.text`. Becomes an ordinary `ctx.chars[i]` / `ctx.parts[i]` (uses a character and part slot) and participates in all text transforms and text-only effects (Write-On, Gradient, Bounding Box, Deform).
4. `ctx.shapes:declare` (Standalone shapes): declared in `OnPreLayout` (up to `ctx.meta.limits.max_shapes` = `4096`; uses zero character/part slots; works with empty text). Ignores `ctx.global` transforms, Write-On, `ctx.global.gradient`, Bounding Box, Deform, and `manual_order_text`. Supports `"back"` / `"front"` / `"text"` layers, `z_index`, parent-child hierarchies, and text or dedicated 3D cameras. Prefer a shape over a custom glyph whenever a background, frame, particle, or rig does not need to flow or deform as text.

### Path coordinates and colon methods

Drawing paths (`MtDrawingPath`) use **Y-down** local coordinates (`1000` units = `1` em, resolution-independent, origin at part center or shape position). Placement coordinates, offsets, pivots, geometry metrics, and custom-glyph `bounds` / `advance_*` are **Y-up**. Build mutable paths with `mt.drawing_path()` or the primitive builders `mt.rect_path`, `mt.circle_path`, `mt.ring_path`, and `mt.sector_path`; compile read-only SVG templates with `mt.svg_path`. `ctx.paths` is rebuilt every frame, so apply path edits every frame; untouched parts keep their glyph outline.

Call methods with a **colon** (`:`); dot syntax fails at runtime. Method-bearing objects: `ctx.paths` (`part`, `character`, `shape`, `select`; `units_per_em` is a number field), `ctx.glyphs` (`declare`, `set_font_by_range`, `set_font_by_text`), `ctx.shapes` (`declare`), `ctx.cameras` (`declare`), `ctx.masks` (`clip`, `cutout`), `MtDrawingPath` (`clear`, `assign`, `set_svg`, `move_to`, `line_to`, `quad_to`, `cubic_to`, `close`, `add_*`, `bounds`, `map_points`), `MtArcLengthPath` (`length`, `at_distance`), and `MtMask` (`feather`, `intersect`, `union`, `subtract`).

```lua
local parts = ctx.paths:select("c1, p8-10, !p9")   -- RIGHT
local parts = ctx.paths.select("c1")               -- WRONG
path:move_to(0, 0)                                 -- RIGHT
```

### Inspector text, line breaks, blank cells, and margins

- **Line breaks**: Inspector text is decoded once before `OnPreLayout`: `\n`, `<br>` forms, and CRLF become LF; escaped `\\n` and `\<br>` remain literal. `ctx.global.text` receives the result. Script-written text is not decoded again, so use actual LF (`"\n"`). Line breaks are excluded from `ctx.chars`.
- **Glyph-less characters**: a space's `geometry.bounds_*` reports its cell (advance along the flow axis including `tracking` and `margins`, or its own advance if those leave none; font cell height in horizontal writing or `1 em` column width in vertical). A zero-width space with no `tracking` or `margins` has zero length along the flow axis, so guard division by `bounds_width` (`bounds_height` in vertical writing). Its `bounds_center_*` aligns with neighbors, so positioning and `mt.layout.match_pose` need no special case for spaces.
- **`ctx.global.margins`**: 1-based array indexed like `ctx.chars`, added in em (with `tracking`) to the advance **after** character `i`. In `OnPreLayout` it has `ctx.meta.limits.max_characters` entries (`#ctx.global.margins` is not the character count). Unset indices add `0`, indices above `max_characters` are ignored, and non-integer/string/zero/negative keys or non-number/non-finite values raise an error (`-1000000..1000000` clamp on finite values). `utf8.len(ctx.global.text)` can differ from shaped `ctx.char_count` (combining marks, ligatures, emoji sequences); do exact-count work in `OnLayout`.

### Custom glyphs

`ctx.glyphs:declare(declaration)` (`OnPreLayout` only; up to `min(max_characters, 6398)` per frame) returns a one-character placeholder string to insert into `ctx.global.text`. Declaration fields:

- `path`: `MtDrawingPath`; part-center origin, Y-down, `1000` units = `1` em; snapshotted at declaration. Omit for an invisible glyph.
- `advance_x` / `advance_y`: default `0`; Y-up, `1000` units = `1` em; downward vertical flow is negative.
- `bounds`: `{minX, minY, maxX, maxY}` (`minX <= maxX`, `minY <= maxY`), baseline origin, Y-up, `1000` units = `1` em. Omitted: `{advance_x/2 + pathMinX, 0, advance_x/2 + pathMaxX, pathMaxY - pathMinY}` (path bottom on baseline). Given `bounds`, its center becomes the part center (in vertical writing, centered on the column axis at mid-advance).

In `OnLayout`, find a placeholder via `ctx.chars[i].text == placeholder`. A combining mark, variation selector, or ZWJ right after a placeholder joins its cluster (not drawn, no advance), changing `text` so `==` misses it.

Decoration that must stay a character without moving the text:

1. Declare with a path and `bounds = {0, 0, 0, 0}` (zero width AND zero height; a box with only one axis zero takes space). `h_align` / `v_align` place text by line advances and font/line-count block (top: `1 em` above topmost descender; bottom: lowest baseline), never by ink or declared bounds; zero-area decorations are excluded from line width, and trailing lines holding only decorations are not counted.
2. Append after the text on a line of its own (`text .. "\n" .. placeholder`).
3. Measure the text in `OnLayout` with `mt.layout.measure_bounds_2d` and place the placeholder with `mt.layout.place_2d` (anchor = ink center).
4. For a backdrop behind the text, set `ctx.output.manual_order_enabled = true` and list the placeholder first in `manual_order_text` (in 3D, view depth decides before manual order).
5. Only if a placeholder must sit inline before other characters: give it `0` advance and cancel trailing tracking with `ctx.global.margins[i] = -ctx.global.tracking` (`i = 1` + non-newline characters before it; holds only when each code point shapes to one character).

```lua
local badge = mt.svg_path("M 0 0 L 24 0 L 24 24 L 0 24 Z", { view_box = { 0, 0, 24, 24 }, em_scale = 1.4 })
local marker = ""

function OnPreLayout(ctx)
    marker = ctx.glyphs:declare({ path = badge, bounds = { 0, 0, 0, 0 } })
    ctx.global.text = ctx.global.text .. "\n" .. marker   -- a line of its own
end

function OnLayout(ctx)
    local textIndices, markerIndex = {}, nil
    for index = 1, ctx.char_count do
        if ctx.chars[index].text == marker then
            markerIndex = index
        else
            textIndices[#textIndices + 1] = index
        end
    end
    local textBounds = mt.layout.measure_bounds_2d(ctx, textIndices)
    if markerIndex ~= nil and textBounds ~= nil then
        mt.layout.place_2d(ctx, ctx.chars[markerIndex], textBounds.center_x, textBounds.center_y)
        ctx.output.manual_order_enabled = true
        ctx.output.manual_order_text = "c" .. markerIndex   -- behind the text
    end
end
```

### Per-character fonts

`ctx.glyphs:set_font_by_range(font_name, first, last?)` and `ctx.glyphs:set_font_by_text(font_name, text)` (`OnPreLayout` only, returns `nil`) lay out part of `ctx.global.text` in another font from `ctx.fonts`. When Morph is enabled, both methods also apply to `ctx.global.morph.to_text`.

1. `set_font_by_range`: 1-based inclusive code points (`utf8.len` indexing, counting `\n` and custom-glyph placeholders; not `ctx.chars` indices). Omitting `last` runs to the end; past-end ranges clamp to the end.
2. `set_font_by_text`: every exact, non-overlapping left-to-right match (no Lua patterns). No match is not an error. For character-by-character reveals, use `set_font_by_range` so the font applies before the full match appears.
3. Later calls win on overlap; call every frame (nothing persists).
4. Assigned characters keep the text em size and use their own font's advances; lines share the text font's baseline, line spacing, alignment, and `ctx.font`. Ligatures and kerning stop at font boundaries. Custom glyphs and emoji are unaffected.
5. An unknown `font_name` stays in the text font without error. Errors: non-string `font_name` or `text`, non-integer `first` / `last`, `first < 1`, `first > last`, empty or invalid-UTF-8 `text`, > `64` distinct font names, > `1024` calls, or `text` > `1024` bytes in one `OnPreLayout`.
6. Standalone GUI/Web simulator previews may render the base text font instead of assigned fonts; the plugin applies all font assignments.

```lua
function OnPreLayout(ctx)
    ctx.global.text = "Today is Sunny"
    ctx.glyphs:set_font_by_text("Inter Bold", "Sunny")
    ctx.glyphs:set_font_by_range("Noto Serif", 1, 5)
end
```

### Ruby (furigana)

Ruby is built into text layout; write ruby notation directly in `ctx.global.text` (and `ctx.global.morph.to_text`) and set `ctx.global.ruby.enabled = true` in `OnPreLayout` instead of laying out reading characters manually.

- Notation: `漢字《かんじ》` attaches a reading to the preceding kanji run (`<< >>` and fullwidth `＜＜ ＞＞` also work). Use `｜` (U+FF5C) to mark an explicit base for non-kanji or partial base runs (`｜ABC《えーびーしー》`, `お｜父《とう》さん`).
- Mono-ruby for per-character motion: `ctx.chars` lists body characters only, and each ruby character inherits its owning base character's transform, opacity, and style. For per-character animations (wave, scatter, stagger), annotate each kanji separately (`東《とう》京《きょう》`) rather than as one group (`東京《とうきょう》`) so each reading moves with its own kanji.
- Determining readings: infer readings from context, giving priority to user-specified readings. When a reading is ambiguous (personal names, place names, coined terms, or words with multiple valid readings), confirm the intended reading with the user before finalizing.
- Auto line spacing: `ctx.global.ruby.auto_line_spacing` (default `true`) adds `max(0, scale + gap)` em to the standard line or column pitch before multiplying by `ctx.global.line_spacing` whenever any non-empty ruby is drawn; set `false` when animating ruby appearance or scale without shifting body lines.
- Decoration inheritance: `ctx.global.ruby.stroke`, `outer_stroke`, `shadow`, and `texture` (all default `true`) control whether ruby inherits those decorations from its base character; `use_color` / `color` override ruby fill color, `use_stroke_color` / `stroke_color` override inherited inner stroke color, and `use_outer_stroke_color` / `outer_stroke_color` override inherited outer stroke color.

### Shapes apart from the text

`ctx.shapes:declare({ path?, layer?, parent?, camera? })` (`OnPreLayout` only) returns a 1-based shape number. Read/edit shapes in `OnLayout` via `ctx.shapes[number]` (`ctx.shape_count`), and edit outlines in `OnPath` via `ctx.paths:shape(number)` (which returns a 1-element array starting from the path `OnLayout` left; `ctx.paths:part`, `character`, and `select` reach text only).

- `path`: `MtDrawingPath` (Y-down, `1000` units = `1` em, snapshotted at declaration; omit for empty). Draw around `(0, 0)`, which is the shape's rotation/scale/pivot origin (`mt.svg_path` with `view_box` centers the view box on `(0, 0)`). In `OnLayout`, `ctx.shapes[i].path` starts each frame as the declared path and is edited in place (`assign`, `clear`, `move_to`, etc.; the field cannot be reassigned).
- `layer`: `"back"` (default, underneath text bodies), `"front"` (above text bodies), or `"text"` (requires `camera = "text"`: while the text is projected, depth-sorted with text characters, text underneath shapes on depth ties; while unprojected, right above the text by `z_index`). All layers stack bottom to top as 1. bounding-box shadow, 2. text and shape shadows, 3. bounding-box fill and border, 4. Keep Sharp light, 5. text and shape bodies, so even a `"back"` shape covers text shadows, the bounding box, and Keep Sharp light where it overlaps them; `layer` and `z_index` only order text and shapes against each other and never change the five-stage order. To show text shadows on top of a background shape, place the shape in a separate node underneath.
- `z_index` (default `0`, set in `OnLayout`): orders shapes within one layer (higher = in front, ties keep declaration order; in projected `"text"` layer, breaks depth ties only). Never crosses layers or depends on `parent`.
- `parent`: number of an earlier shape (anything else errors; omit for none). Child transforms (`offset_*`, `pivot_*`, `scale`, `stretch_*`, `rotation`, `z`, `yaw`, `pitch`) operate in the parent's transformed space (`0.5, 0.5` sits on the parent's origin; parent `scale = 0` collapses children). Style and `opacity` are not inherited from parent shapes. Only a shape can be a parent.
- `camera`: `"text"` (the text's `ctx.camera`; `ctx.global` transforms still do not move the shape, and unprojected text keeps the shape flat) or a number from `ctx.cameras:declare()`. Omit (`nil`) for 2D canvas-fixed shapes (`camera = 0` is rejected at declaration, though `ctx.shapes[i].camera` reads back `0`; `z`/`yaw`/`pitch` have no effect without a camera). Children inherit their parent's camera; naming a different camera (including mixing `"text"` and a shared camera number) or adding a camera under a 2D parent raises an error.
- `ctx.shapes[i].gradient` (`OnLayout`, reset every frame): shape-local fill gradient (`linear` / `radial` / `conic`, optional `stops`). Defaults: `color_space = "none"`, `type = "linear"`, `radial_fit = "ellipse"`, `end_color = { r = 1, g = 0.5, b = 0, a = 1 }`, `midpoint = 0.5`, `angle = 270`, `start_position = 0.2`, `end_position = 0.8`, `center_x = 0.5`, `center_y = 0.5`, `stops = nil`. Starts from the shape's resolved fill color when `stops` is `nil` (disabled when `ctx.global.fill.transparent == true` and `shape.fill.use == false`). Measured on the shape's own frame path before transforms, so it moves, rotates, tilts, and mirrors with the shape (for an unparented, unmirrored, uniformly stretched shape, subtract `rotation` from `angle` to align with canvas axes).
- Appearance inheritance: shapes inherit Global `fill`, `stroke`, `shadow`, `blur`, `texture`, and `opacity` (`global.opacity * shape.opacity`). Override unwanted styles on `shape` in `OnLayout`, and fade text via `ctx.chars[i].opacity` when shapes must stay visible.
- Full-screen sizing: `1` canvas height = `1000 / ctx.font.em_size` path units; `1` canvas width = `(1000 / ctx.font.em_size) * ctx.canvas.aspect_ratio`.
- Helper compatibility:
  - Supported on shapes: `mt.layout.place_2d`, `get_canvas_position_2d`, `canvas_to_offset_2d` (anchor = path origin; works through parent transforms, using damped least squares if a parent collapses rather than raising an error), and the four camera helpers `canvas_to_screen`, `screen_scale`, `above_on_screen`, `face_camera` (require the shape to have a camera).
  - Unsupported on shapes: `pivot_at_2d`, `measure_bounds_2d`, `match_pose`, `mt.<group>.resolve`, `mt.bounce_ground`, `mt.bounce_wall`.

```lua
local rectangle = mt.rect_path({ width = 1000, height = 600 })
local background

function OnPreLayout(ctx)
    background = ctx.shapes:declare({ path = rectangle })
end

function OnLayout(ctx)
    local shape = ctx.shapes[background]
    shape.fill.use = true
    shape.fill.color = { r = 0.1, g = 0.1, b = 0.3, a = 1.0 }
    shape.stroke.use = true
    shape.stroke.width = 0.0
end
```

#### Shared cameras (shapes and fixed-path masks)

- `ctx.cameras:declare()` (`OnPreLayout` only; up to `16` per frame) returns a 1-based camera number separate from `ctx.camera`.
- `ctx.cameras[number]` (`OnLayout` only, read/write) has the same 11 fields, units, and directions as `ctx.camera` (see "Camera directions and 3D projection"). Every frame it resets to defaults (`target_x = 0.5`, `target_y = 0.5`, `target_z = 0`, `orbit_x = 0`, `orbit_y = 0`, `roll = 0`, `perspective = 0.5`, `distance_scale = 1`, `zoom = 1`, `lens_shift_x = 0`, `lens_shift_y = 0`): write every changed field every frame. `perspective` clamps to `0..5`; `distance_scale` and `zoom` clamp to `0.001..1000000`.
- At `perspective = 0.5`, `distance_scale = 1`, and neutral orbit/zoom, the camera is `2` canvas heights from `z = 0`. A point at `z = 0` projects to its placed coordinates only when `target_x = target_y = 0.5`. To scale a shape about its own position `(px, py)` as it moves in `z`, set `target_x = px`, `target_y = py`, `lens_shift_x = px - 0.5`, `lens_shift_y = py - 0.5`.
- Paint order: shapes sharing one camera, layer, and `z_index` paint farthest first (ties keep declaration order, which rounding can flip; assign distinct `z_index` when order matters). Shapes on different cameras or without cameras order only by layer, `z_index`, and declaration order.
- A shape whose projected pose overflows or becomes non-finite is skipped without affecting the rest of the frame.

### Part selector grammar and manual draw order

Selector syntax (shared by `ctx.paths:select`, `mt.target.chars`, `mt.target.parts`, and `ctx.output.manual_order_text`):

- Tokens are separated by commas or spaces: `c<n>` (1-based character), `p<n>` (1-based global part), `<n>` (bare number), `<a>-<b>` (inclusive range; a bare endpoint inherits the other endpoint's prefix; mixed `c`/`p` endpoints are invalid), and `!` (exclude; `ctx.paths:select` and `mt.target.*` only).
- `ctx.paths:select(selector)` (`OnPath`): bare number = part; exclusions apply anywhere and exclusion-only selects nothing; returns ascending parts (selecting the same part twice in a frame returns the same mutable object).
- `mt.target.chars(ctx, spec, options?)` / `mt.target.parts(ctx, spec, options?)` (`OnLayout` / `OnPath`): return ascending integer arrays. `chars` treats bare numbers as characters (including a character if any of its parts is selected); `parts` treats bare numbers as parts. `options.empty` is `"none"` (default) or `"all"` when positive (non-`!`) tokens match no parts before exclusions (exclusions still apply).
- `ctx.output.manual_order_text` (`OnLayout`; build safely with `mt.order_text({ mt.CHAR + i, mt.PART + p })`): bare number = part; invalid tokens are ignored; duplicates keep their first occurrence; a range runs from the endpoint written first (`c3-c1` = 3, 2, 1). Listed elements move to the **front** of the draw/reveal queue (painted first = **behind** the rest; characters rank by their earliest part and paint as one block; ordering is based on undeformed layout, not animated positions). **Unlisted parts are not hidden** and follow in base layout order (visibility is controlled by `write_on_start` / `write_on_end`). 2D painting follows manual order; in 3D, view depth is primary and manual order, stroke order, then layout order break equal-depth ties; Write-On follows manual order in both 2D and 3D.

### Mask contract

Masks map every canvas point to an opacity in `0..1` (contours: `1` inside / `0` outside with antialiasing; ramps and feathered masks: gradual). All masks are immutable; to animate a mask, create a new one each frame. Exact option keys, defaults, and clamping rules are in the `mt.mask.*` / `mask:*` full reference entries.

- **Build & compose**: `mt.mask.from_path(path, options?)` (any phase/top-level; snapshots `1000`-units/em geometry and resolves with the applying frame's canvas and camera, failing at render if a named shared camera was not declared), `mt.mask.from_elements(source, options?)` (`OnLayout` / `OnPath` only; snapshots current post-deformation contour at creation time, so edit paths first and recreate every frame rather than retaining across frames), `mt.mask.linear(options)` / `mt.mask.radial(options)` (flat 2D canvas ramps; `ease` or `stops` curves sample once at creation into `65` points clamped to `0..1`), plus `mask:feather(amount_x, amount_y?)` (`0..10` em applied on canvas after projection), `mask:intersect(other)`, `mask:union(other)`, and `mask:subtract(other)`.
- **Composition semantics & limits**: opacities combine as `intersect = a * b`, `union = a + b - a * b`, `subtract = a * (1 - b)`. Contour-only masks combine geometrically before antialiasing (no double-antialiased seams); expressions involving linear, radial, or feathered masks combine per pixel and are capped at `64` nesting levels and `1024` terms (contour-only expressions have no limit).
- **Apply**: `ctx.masks:clip(target, mask)` (multiplies target by `opacity`) or `ctx.masks:cutout(target, mask)` (multiplies by `1 - opacity`), in `OnLayout` / `OnPath`, at most `4096` non-empty applications per frame across both hooks. No third argument and no automatic source hiding (use `opacity` to hide a source).
- **Targets, batching & effects**: sources and targets accept a character, shape, `ctx.chars`, `ctx.shapes`, or a dense mixed list (source list = contour union; duplicates in one list count once; applying a second mask to an already masked target raises an error). Empty source -> empty mask (`clip` hides all, `cutout` keeps all); empty target list -> no-op after validation (`nil` is an error). Consecutive draw-order targets of one call composite normally together (overlaps, stroke, gap, blur, glow) and are masked once (non-target gaps or separate calls mask separately; draw order never changes); body and shadow are masked separately with the same mask; masking runs after target blur, shadow, and glow.
- **Units & emoji**: positions are Y-up canvas ratios; lengths/feather are in em (`1 em = 10%` canvas height = `1000` path units). Masks use contours/ramps, not source color/opacity/effect alpha (`include_stroke` defaults to `true`). Color emoji can be mask targets, and can be mask sources only when replaced by outline geometry (`ctx.global.emoji.use_outline = true` or `OnPath` override).

```lua
-- A horizontal band built once from a fixed path, minus the first character's fill.
local band = mt.mask.from_path(mt.rect_path({ width = 4000, height = 500 }))

function OnLayout(ctx)
    local first = mt.mask.from_elements(ctx.chars[1], { include_stroke = false })
    ctx.masks:clip(ctx.chars, band:subtract(first))
end
```

```lua
-- A soft edge that sweeps across the text: masks are immutable, so build a new one each frame.
function OnLayout(ctx)
    local sweep = mt.mask.linear({ offset_x = mt.clamp(ctx.time / 2, 0, 1), width = 1.5, ease = "in_out_sine" })
    ctx.masks:clip(ctx.chars, sweep:union(mt.mask.radial({ outer_radius = 1 }):feather(0.2)))
end
```

## 8. Script metadata header

Leading Lua comments configure the simulator and host; they are not runtime API. The header is the unindented `--` lines at the top of the file; the first blank line, indented line, code, or `--[[` ends single-line directive parsing, and directives after that are ignored. The plugin reads only `@api_level`, `@input`, and `@time_independent`; every other directive configures only the simulator.

```lua
-- @api_level 18
-- @duration 5.0           -- the length the script is made for, in seconds
-- @input number 1 "Amplitude" default=15.0
```

- `@api_level`: declare the target API level in complete new scripts. It makes unsupported plugin versions reject the script cleanly instead of failing at runtime.
- `@duration`: the clip length the script is made for; the simulator previews that long. The plugin does not read it: there the clip gives the length.
- `-- @time_independent` (no value): declares identical output across time while Inspector values are unchanged, letting the host reuse the overlay and skip frame-varying notification. It is an author promise, not analysis: do not declare it for output depending on `ctx.time`, `ctx.frame`, timeline information, call counts, or external state. Inspector changes (including animated `@input` slots), source edits, and render size changes still invalidate reuse; other time-varying effects stay active. The simulator parses it but keeps evaluating preview frames.

The simulator and the sample browser also read the directives below. `@MugTypography` must appear within the first 5 lines for the simulator to recognize the script.

```lua
-- @MugTypography
-- @required 3d            -- turn on the simulator's 3D projection
-- @title Falling Letters
-- @author Mug
-- @version 1.0
--[[ @description
Characters fall into place one by one.
]]
--[[ @description.ja
文字が一つずつ落ちて定位置に収まります。
]]
```

- `-- @animation_id FAD002`: ID of a bundled sample only (its genre's three capital letters + a three-digit number), shown in the sample browser. Do not write it in your own scripts. Not a runtime API.

Description metadata:

- Default: `--[[ @description\n<text>\n]]`.
- Translation: `--[[ @description.<locale>\n<text>\n]]`; e.g. `ja`, `en`, `en-US`.
- Locale tags: case-insensitive; first declaration per locale wins.
- Display fallback: nonempty exact locale, nonempty base language, default.
- Search: default and all translations, independent of display locale.
- Content: one sentence describing visible motion; English <=30 words preferred; no API names or settings lists.
- Ordering: all single-line metadata before any description block; the first `--[[` ends header-directive parsing.
- Host: descriptions are Lua comments, ignored by the plugin.

`@recommend` sets the simulator's initial scene. Use it **only** when the effect needs specific conditions; otherwise do not pin text, position, or background, or it becomes unclear whether a result came from the script or the preset. Use exactly these spellings; colors are `#RRGGBB` or `#RRGGBBAA`:

- `@recommend bg <spec>`: a color, or `checkerboard` / `solid`; both may share a line: `bg checkerboard #ffffff`.
- `@recommend fill <#hex>`: global fill color.
- `@recommend gradient <#hex>`: global gradient **end** color; the fill color is the other end.
- `@recommend pos <X> <Y>`: global position; larger X is right, larger Y is up; center is `0.5 0.5`.
- `@recommend text "<string>"`: quoted; `\n` is a newline. `""` starts the scene with no text, for a full-screen effect that draws without body text.
- `@recommend vertical <boolean>`: initial writing direction on load; not enforced during evaluation.
- `@recommend lang <code>`: picks a font for that language, e.g. `ja`; inferred from `text` when omitted.

`@input` exposes a user-editable, keyframeable Inspector parameter, read from the matching `ctx.inputs` array. Use it for coefficients, colors, booleans, or text the user should control; do not declare unused slots.

Syntax: `@input <type> <index> "<label>" [default=<value>]` (max `8192` bytes per directive line; each `(type, index)` pair at most once; only declared slots appear in the Inspector and read host values; undeclared slots always return their type default):

- `number`: `1..14` (`ctx.inputs.numbers[index]`); finite default `-1000000..1000000`; omitted `0.0`.
- `color`: `1..8` (`ctx.inputs.colors[index]`); default `{r, g, b, a}`, channels `0..1`; omitted `{1, 1, 1, 1}`.
- `text`: `1..4` (`ctx.inputs.texts[index]`); quoted single-line NUL-free UTF-8 default `<= 4096` bytes; omitted `""`.
- `boolean`: `1..8` (`ctx.inputs.booleans[index]`); default `true` or `false`; omitted `false`.
- `label`: quoted NUL-free UTF-8, `1..64` bytes; escapes in label and text default are `\"` and `\\` only.

## 9. Execution environment

- Available standard libraries: `math`, `string`, `table`, `utf8`, safe base functions.
- Unavailable: `coroutine`, `os`, `io`, `package`, `require`, `dofile`, `loadfile`, `load`, `debug`, `collectgarbage`, `rawget`, `rawset`, `getmetatable`, `setmetatable`. No file, network, or process access.
- Resource limits: `5,000,000` instructions per callback invocation; `192 MiB` memory. Exceeding either aborts the frame.
- `print(...)`: writes to the simulator Output panel; in the plugin it goes only to the plugin log, which users do not see.
- Operations that raise an error: writing a non-writable field or outside its `W:` phase, writing an unknown field (including `use` on `ctx.global.blur` or `ctx.global.texture`), type mismatch, replacing or resizing `ctx.chars` / `ctx.parts`, assigning an invalid string to an enumerated field, or passing a non-finite number (`NaN` / `inf`) to any `ctx` number field or ranged API argument.

### Runtime debugging with print

1. Do not add `print(...)` in normal generation or static fixes (syntax, API usage, units, Inspector overrides), and do not request simulator logs then.
2. Only for runtime-dependent issues (unexpected curves, timing glitches, boundary states), insert temporary `print(...)` calls for the suspect values.
3. Then ask the user to mark the range on the timeline if needed, click the Frame Dump button (bug icon), and share the log. It contains a `=== SIMULATOR CONTEXT ===` header (canvas size, FPS, text, global Inspector settings, Script Inputs, character topology) followed by `=== FRAME LOGS ===`.
4. Remove all diagnostic `print(...)` calls from the final script.

## 10. Complete example

Preserves Inspector transforms and uses fixed-duration transitions. The number input is a canvas-height displacement ratio.

```lua
-- @MugTypography
-- @title Staggered Drop
-- @version 1.0
-- @api_level 18
-- @input number 1 "Travel" default=0.15
--[[ @description
Letters drop into place and leave downward with staggered timing.
]]

function OnLayout(ctx)
    local intro, outro = mt.timeline.intro_outro_seconds(ctx, 0.5, 0.5)
    local travel = ctx.inputs.numbers[1]
    for _, character, info in mt.each_char(ctx) do
        local enter = mt.ease.out_cubic(mt.stagger_progress(intro, info.progress, 0.3))
        local leave = mt.ease.in_cubic(mt.stagger_progress(outro, info.progress, 0.3))
        character.offset_y = character.offset_y + (1.0 - enter) * travel - leave * travel
        character.opacity = character.opacity * enter * (1.0 - leave)
    end
end
```

## 11. Motion design and animation principles

Start from the user's requested mood, restraint, readability needs, and genre conventions. Principles are tools for that intent, not effects every script must show. A raw mathematical mapping often feels flat, but linear, uniform, or minimal motion is correct when the concept is mechanical, synchronized, restrained, or informational. Build only the complexity the concept needs.

1. Interpret intent through metaphor: translate the prompt into a physical or visual concept (elastic impact, zero-gravity float, optical slit-scan, mechanical unfolding) and let every parameter serve it.
2. Select supporting principles from timing, anticipation, follow-through, staging, squash and stretch, and overlapping action:
   - Weight and inertia: purposeful acceleration or deceleration for physical motion; anticipation and settling when the material calls for it.
   - Elasticity and mass: proportional deformation (`stretch_x` / `stretch_y` with inverse volume conservation, or `mt.bounce_ground` / `mt.impact_squash`) and deliberate edge/baseline pivots (`mt.layout.pivot_at_2d`) only for materials that bend, compress, or rebound.
   - Overlapping action: stagger characters, parts, or secondary properties (`mt.stagger_progress`, `mt.stagger_pattern`) for organic subjects; keep them synchronized for rigidity, machinery, ceremony, or clarity.
3. Leverage Mug Typography's built-in helpers instead of re-implementing math from scratch:
   - Ballistic motion and squash-and-stretch: `mt.bounce_ground` and `mt.bounce_wall` (call once per item per frame after scale/stretch); raw trajectories and impulses via `mt.bounce_y`, `mt.bounce_x`, `mt.impact_squash`, `mt.projectile_2d`, `mt.friction_decay`, and `mt.spring`.
   - Procedural motion and deterministic randomness: `mt.wiggle`, `mt.noise1`, `mt.noise2`, `mt.wave*`, `mt.cycle`, `mt.pingpong`, and `mt.random` / `mt.random_range` / `mt.distributed_random` seeded with `ctx.meta.instance_seed`.
   - Multi-line, script-class, and synchronized layouts: `mt.layout.group_by_line`, `mt.text.classify` (`"kanji"`, `"hiragana"`, `"katakana"`, `"latin"`, `"digit"`, `"punctuation"`, `"space"`, `"other"`) + `mt.layout.flow_scaled`, and `mt.layout.match_pose`.
   - Curves and paths: `mt.path.arc_length` (`path:at_distance`) and `mt.layout.queue_on_path`.
   - Part disassembly and outline warping: `mt.each_part` in `OnLayout`; `ctx.paths` + `path:map_points` in `OnPath`.
   - Standalone shapes, masks, and custom glyphs: `ctx.shapes:declare` + `ctx.cameras:declare` for backgrounds, particles, and rigs; `mt.mask.*` + `ctx.masks:clip` / `:cutout` for vector/ramp masking; `ctx.glyphs:declare` for inline symbols that follow text transforms.
   - Optical, focus, and glow effects: `blur` (`amount_x`, `amount_y`, `glow`, `keep_sharp`) for rack-focus, directional smear, and sharp-over-glow neon; `shadow` (`blur_x`, `blur_y`, `glow`, `color`, plus `ctx.global.shadow.distance` / `angle`) for halos; `gradient` and `mt.color.lerp_oklab` / `lerp_oklch` / `from_okhsl` for perceptual color choreography.

Read the relevant section or entry before using any of these. Finally, confirm the script still conveys the concept without breaking the user's constraints or adding motion with no clear role.

## 12. Checklist before returning a script

The field tables and contract sections define the values; verify the script's use of them:

1. Frame independence: all values derive from current inputs; no `x = x + 1` style accumulation; shared locals are overwritten each frame before use (Callbacks).
2. Access: each write is allowed by the field's `W:` phases (writing `ctx.global` in `OnLayout` or `ctx.camera` in `OnPath` raises an error); layout counts and element collections are read only in `OnLayout` / `OnPath` (`ctx.cameras` is unavailable in `OnPath`); indexes are 1-based (Callbacks).
3. Units and reference points: offsets and pivots are composed around `0.5` (`offset + delta`), never reset to a bare `0.0`; no `geometry` canvas coordinate is assigned to a pivot; em lengths such as `shadow.distance` and `blur.amount_*` stay near font-size scale; pre/post-global spaces match (Coordinates and transforms).
4. Direction: 2D angles are clockwise-positive (`shadow.angle = 90` is down); vectors from an angle use `mt.polar_offset_2d`; drawing paths are Y-down while placement and offsets are Y-up (Coordinates and transforms; Paths, text and drawing order).
5. Placement: measured post-global positions (`measure_bounds_2d`, `get_canvas_position_2d`) go through `place_2d` / `canvas_to_offset_2d` / `pivot_at_2d`; pivots change only to change a rotation/scale reference; per-character `scale` / `stretch_*` changes are followed by one `mt.layout.flow_scaled` call after the last `scale` / `stretch_*` / `rotation` write when spacing must follow; custom-glyph decorations declare `bounds = {0, 0, 0, 0}`, sit on their own line, are placed by measurement, and are ordered in front or behind on purpose, whereas standalone backgrounds/frames use `ctx.shapes` (Coordinates and transforms; Paths, text and drawing order).
6. Inspector composition: unrelated settings are preserved; direct assignments are intentional replacements; each individual style (`fill`, `stroke`, `shadow`, `texture`, `blur`) is paired with `use = true` in the same callback and keeps effective inherited components via `mt.<group>.resolve` for partial changes (Inspector composition and style inheritance).
7. Timing: fixed-duration transitions use `mt.timeline.intro_outro_seconds` or `mt.timeline.remaining`; clip-proportional timing is intentional; random ordering/stagger is seeded with `ctx.meta.instance_seed` (Time and transitions).
8. API calls: defaults, enums, table shapes, and argument units come from the full entries; `ctx.paths`, `ctx.glyphs`, `ctx.shapes`, `ctx.cameras`, `ctx.masks`, `path`, and `mask` methods use colons (`:`) (Reference lookup; Paths, text and drawing order).
9. Rendering policy: 3D is disabled (`ctx.output.force_disable_3d_projection = true`) only when explicitly required; textures are added only when the request or material requires them (Essential contract).
10. Color: OKLab (`lerp_oklab`) for blending, OKLCH (`lerp_oklch`, `from_oklch` with `hue01` in `[0, 1)`) for hue travel, OKHSL (`from_okhsl`) rather than OKHSV for lightness changes (Colors, gradients and textures).
11. Delivery: complete new scripts declare the target API level in `-- @api_level`; `@input` declarations match used `ctx.inputs` slots; diagnostic `print(...)` calls are removed (Script metadata header; Execution environment).
12. Creative intent: requested restraint and readability are respected; built-in physics, layout, path, part, shape, mask, and optical helpers are used where appropriate; each secondary motion or optical change serves the requested effect (Motion design and animation principles).

State assumptions that affect the result and any required facts that remain unknown.

## 13. ctx reference

Format: `path : type [R:readable phases  W:writable phases]`, then unit metadata,
then description. Phases are `pre` / `layout` / `path`, and `all` is all three.
Indices are 1-based.

### ctx

```text
ctx.time : number [R:all read-only]
 unit=seconds
 Current clip-local time in seconds (0 at the clip head).
ctx.frame : number [R:all read-only]
 unit=frames
 Current clip-local frame number (0 at the clip head). May include subframes.
ctx.fps : number [R:all read-only]
 unit=fps
 Frames per second.
ctx.char_count : integer [R:layout,path read-only]
 Number of active characters after layout generation.
ctx.shape_count : integer [R:layout,path read-only]
 Number of shapes declared for this frame; ctx.char_count counts the text only.
ctx.part_count : integer [R:layout,path read-only]
 Number of active parts after layout generation.
ctx.canvas : MtCanvas [R:all read-only]
 Canvas dimensions.
ctx.fonts : string[] [R:all read-only]
 Font names accepted by ctx.global.font_name, indexed from 1.
ctx.timeline : MtTimeline [R:all read-only]
 Host clip timing information.
ctx.font : MtFontMetrics [R:layout,path read-only]
 Resolved font metrics in normalized canvas coordinates.
ctx.meta : MtMeta [R:all read-only]
 Read-only API, plugin, and capability metadata.
ctx.inputs : MtScriptInputs [R:all read-only]
 Fixed Inspector input arrays.
ctx.global : MtGlobal [R:all read-only]
 Global parameters (writable in OnPreLayout).
ctx.camera : MtCamera [R:all read-only]
 Camera of the text (writable in OnPreLayout and OnLayout). Camera fields say where the camera goes; the picture moves the other way unless the field says otherwise.
ctx.chars : MtCharacter[] [R:layout,path read-only]
 Resolved characters, indexed from 1.
ctx.parts : MtPart[] [R:layout,path read-only]
 Resolved parts, indexed from 1.
ctx.masks : MtMaskCollection [R:layout,path read-only]
 Apply a completed mask to current characters or shapes in OnLayout and OnPath.
ctx.paths : MtPathCollection [R:path read-only]
 Lazy selector for normalized drawing paths available in OnPath.
ctx.glyphs : MtGlyphDeclarations [R:pre read-only]
 Custom glyph declarations and font assignments accepted before shaping and layout.
ctx.shapes : MtShapes [R:all read-only]
 Shapes laid out apart from the text: declare them in OnPreLayout, then read them by one-based shape number in OnLayout and OnPath.
ctx.cameras : MtShapeCameras [R:pre,layout read-only]
 Shared cameras for shapes and fixed-path masks. Declare them in OnPreLayout, then read and write them by one-based camera number in OnLayout. Separate from the text camera ctx.camera.
ctx.bounding_box : MtBoundingBox [R:layout,path read-only]
 Writable bounding-box drawing parameters.
ctx.output : MtOutput [R:layout,path read-only]
 Writable output filtering and ordering parameters.
```

### ctx.canvas

```text
ctx.canvas.width : number [R:all read-only]
 unit=px  base=canvas width
 Canvas width in pixels.
ctx.canvas.height : number [R:all read-only]
 unit=px  base=canvas height
 Canvas height in pixels.
ctx.canvas.aspect_ratio : number [R:all read-only]
 unit=ratio  base=width / height
 Canvas width divided by height.
ctx.canvas.pixel_aspect_ratio : number [R:all read-only]
 unit=ratio  base=pixel width / pixel height
 Host project pixel aspect ratio.
```

### ctx.timeline

```text
ctx.timeline.available : boolean [R:all read-only]
 Whether the host supplied a finite clip range.
ctx.timeline.start_frame : number [R:all read-only]
 unit=frames
 First frame of the clip range in clip-local time (always 0 while available).
ctx.timeline.end_frame : number [R:all read-only]
 unit=frames
 Last frame of the clip range in clip-local time (equals duration_frames).
ctx.timeline.duration_frames : number [R:all read-only]
 unit=frames
 Clip range length measured from start_frame to end_frame.
ctx.timeline.duration_seconds : number [R:all read-only]
 unit=seconds
 Clip range length in seconds.
ctx.timeline.progress : number [R:all read-only]
 unit=unit_interval
 Current normalized progress through the clip range, clamped to 0 through 1.
```

### ctx.font

```text
ctx.font.em_size : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas height (1.0 em)
 One untransformed em normalized by canvas height.
ctx.font.ascent : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas height
 Font ascent normalized by canvas height.
ctx.font.descent : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas height
 Positive font descent magnitude normalized by canvas height.
ctx.font.line_height : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas height
 Recommended font line height normalized by canvas height, line gap included. Lines are laid out (ascent + descent) * line_spacing apart (with max(0, ruby.scale + ruby.gap) em added to the base pitch when ruby is drawn and ctx.global.ruby.auto_line_spacing is true), not this far.
ctx.font.units_per_em : number [R:layout,path read-only]
 unit=font_design_units  base=em square
 Font design units per em.
```

### ctx.meta.capabilities

```text
ctx.meta.capabilities.has_3d : boolean [R:all read-only]
 Whether 3D projection is enabled for the current preset, so that 3D settings affect rendering.
```

### ctx.meta

```text
ctx.meta.api_level : integer [R:all read-only]
 Mug Typography Lua API compatibility level.
ctx.meta.plugin_version : string [R:all read-only]
 Plugin version for diagnostics and display.
ctx.meta.capabilities : MtCapabilities [R:all read-only]
 Features the current preset provides.
ctx.meta.limits : MtLimits [R:all read-only]
 Maximum numbers of characters, parts and shapes for this instance.
ctx.meta.instance_seed : integer [R:all read-only]
 Random seed of this node, from `0` to `2^31-1` inclusive. It is chosen at random when the node is created and saved with the project, so it stays the same when the project is reopened; a duplicated node keeps the seed of the original. Use it with `mt.random` / `mt.random_range` instead of a fixed literal seed so per-character variance differs across nodes instead of repeating the same pattern.
```

### ctx.meta.limits

```text
ctx.meta.limits.max_characters : integer [R:all read-only]
 Maximum number of characters the preset can lay out and expose to scripts. The Trial version returns the same value, although it lays out only the first 8 characters.
ctx.meta.limits.max_parts : integer [R:all read-only]
 Maximum number of parts this instance can lay out and expose to scripts.
ctx.meta.limits.max_shapes : integer [R:all read-only]
 Maximum number of shapes this instance can lay out and expose to scripts; shapes use no character or part slots.
```

### ctx.inputs

```text
ctx.inputs.numbers : number[] [R:all read-only]
 unit=unitless
 Length 14; 1-based numeric inputs. Undeclared slots return 0.0.
ctx.inputs.colors : MtColor[] [R:all read-only]
 Length 8; 1-based RGBA color inputs. Undeclared slots return {1, 1, 1, 1}.
ctx.inputs.texts : string[] [R:all read-only]
 Length 4; 1-based single-line text inputs. Undeclared slots return "".
ctx.inputs.booleans : boolean[] [R:all read-only]
 Length 8; 1-based checkbox inputs. Undeclared slots return false.
```

### ctx.global

```text
ctx.global.text : string [R:all W:pre]
 Text to shape and lay out (UTF-8). Inspector line-break syntax is interpreted before `OnPreLayout`; script-written text is not decoded again. Changing it reshapes the text and regenerates the character and part counts.
ctx.global.font_name : string [R:all W:pre]
 Font family identity used for shaping; one of `ctx.fonts`.
ctx.global.tracking : number [R:all W:pre]
 unit=em  base=font size (1.0 = 1 em)
 Additional character tracking, added to each character's trailing advance.
ctx.global.kerning_mode : string [R:all W:pre]
 values=optical|metrics
 Automatic kerning mode controlled by `optical_kerning`: `"optical"` (default) uses hybrid punctuation (`palt`/`vpal` with fallback) and outline-based kerning; `"metrics"` applies OpenType `palt`+`kern` (horizontal) or `vpal`+`vkrn` (vertical) with fallback for unsupported punctuation.
ctx.global.optical_kerning : number [R:all W:pre]
 unit=unit_interval  neutral=0  range=0..1
 Automatic kerning strength in the range 0 to 1 for the active `kerning_mode`, applied after `space_width` and before `auto_space`, `tracking`, and `margins`. In `"optical"` mode, punctuation is trimmed position-independently, Kanji-Kanji, Western-Western, and Kanji-Western pairs stay unchanged, and kana tightens against Kanji, Western, and allowed sides of punctuation.
ctx.global.auto_space : number [R:all W:pre]
 unit=em  neutral=0  min=0  base=font size (1.0 = 1 em)
 Automatic spacing in em inserted between adjacent Japanese (Han, Hiragana, Katakana, U+30FC, U+FF70, U+3006) and Western (Latin excluding fullwidth/Roman numerals, ASCII digits) font glyphs in horizontal and vertical writing, applied after `optical_kerning` and before `tracking` and `margins`. Inspector choices map to 0, 0.125, and 0.25. Excluded from `geometry.advance_x` / `advance_y` and ruby runs.
ctx.global.space_width : number [R:all W:pre]
 unit=multiplier  neutral=1  min=0
 Advance multiplier for outline-free Unicode `White_Space` font glyphs (including ASCII and full-width spaces) in horizontal and vertical writing, applied before `optical_kerning`, `auto_space`, `tracking`, and `margins`. Zero-width spaces, custom glyphs, color emoji, spaces with outlines or combining marks, and ruby spaces are unchanged.
ctx.global.line_spacing : number [R:all W:pre]
 unit=multiplier  neutral=1
 Line spacing multiplier: of the font line height (ctx.font.ascent + ctx.font.descent) in horizontal writing, of 1.2 em between columns in vertical writing. When non-empty ruby is drawn and ctx.global.ruby.auto_line_spacing is true, max(0, ruby.scale + ruby.gap) em is added to that standard pitch before multiplying.
ctx.global.vertical : boolean [R:all W:pre]
 Whether vertical writing is enabled.
ctx.global.single_part_glyph : boolean [R:all W:pre]
 Combine each character's outlines into one part (rebuilds layout; default false in Scripting preset). Set true for fades/translucency without per-part motion to remove darker contour overlaps and internal stroke boundaries, or when morphing whole characters into a single-part custom glyph. Keep false for per-part effects (ctx.parts, mt.each_part, part Write-On, text-to-text Morph, ctx.paths). Custom glyphs and color emoji keep their own parts.
ctx.global.h_align : string [R:all W:pre]
 values=left|center|right
 Horizontal alignment.
ctx.global.v_align : string [R:all W:pre]
 values=top|center|bottom|baseline
 Vertical alignment.
ctx.global.margins : number[] [R:all W:pre]
 unit=em  base=font size (1.0 = 1 em)
 Per-character margins, added to each character's trailing advance (same unit as `tracking`). Unset indices add nothing; in `OnPreLayout` it has `ctx.meta.limits.max_characters` entries.
ctx.global.emoji : MtGlobalEmoji [R:all W:pre]
 Emoji placement and font settings. Changing any value rebuilds the layout, so avoid animating them every frame.
ctx.global.ruby : MtGlobalRuby [R:all W:pre]
 Ruby (furigana) notation, placement, font, color, and decoration inheritance settings. Changing layout settings rebuilds the layout.
ctx.global.morph : MtGlobalMorph [R:all W:pre]
 Morph settings, initialized from the Inspector each frame. Values written in OnPreLayout replace the Inspector values for this frame; the Inspector values and keyframes stay unchanged. The start text is ctx.global.text.
ctx.global.position_x : number [R:all W:pre]
 unit=canvas_ratio_position  base=canvas width (0.5 = center)
 Global X position; 0.5 is the canvas center.
ctx.global.position_y : number [R:all W:pre]
 unit=canvas_ratio_position  axis=y_up  base=canvas height (0.5 = center)
 Global Y position; 0.5 is the canvas center and values grow upward.
ctx.global.rotation : number [R:all W:pre]
 unit=degrees  neutral=0  axis=clockwise_positive
 Global rotation in degrees. Positive turns clockwise: 90 makes what pointed up point right.
ctx.global.yaw : number [R:all W:pre]
 unit=degrees  neutral=0  axis=object_yaw  base=+ turns the right edge toward the viewer (-Z)
 Global yaw in degrees; used by the 3D preset.
ctx.global.pitch : number [R:all W:pre]
 unit=degrees  neutral=0  axis=object_pitch  base=+ turns the top edge toward the viewer (-Z)
 Global pitch in degrees; used by the 3D preset.
ctx.global.scale : number [R:all W:pre]
 unit=multiplier  neutral=1
 Uniform global scale. It reaches depth too: it scales the characters' and parts' z and the depth of what is turned. `0` and negative values are accepted, and a negative value also reverses that z, so what was behind comes to the front.
ctx.global.stretch_x : number [R:all W:pre]
 unit=multiplier  neutral=1  base=horizontal
 Horizontal global stretch. It does not reach depth, and `0` and negative values are accepted.
ctx.global.stretch_y : number [R:all W:pre]
 unit=multiplier  neutral=1  base=vertical
 Vertical global stretch. It does not reach depth, and `0` and negative values are accepted.
ctx.global.pivot_x : number [R:all W:pre]
 unit=canvas_ratio_displacement  neutral=0.5  base=canvas width, measured from global.position
 Global pivot X displacement from global position in canvas-normalized units; 0.5 means zero displacement.
ctx.global.pivot_y : number [R:all W:pre]
 unit=canvas_ratio_displacement  neutral=0.5  axis=y_up  base=canvas height, measured from global.position
 Global pivot Y displacement from global position in canvas-normalized units; 0.5 means zero displacement and values grow upward.
ctx.global.opacity : number [R:all W:pre]
 unit=unit_interval  neutral=1  range=0..1
 Overall opacity multiplier in the range 0 to 1 applied to everything the effect draws (fill, gradient, stroke, shadow, bounding box). It is applied as alpha after the colors are resolved, so it does not take part in `fill.use`.
ctx.global.fill : MtGlobalFill [R:all W:pre]
 Global fill color settings.
ctx.global.gradient : MtGradient [R:all W:pre]
 Global gradient settings.
ctx.global.texture : MtTexture [R:all W:pre]
 Global texture (fill material) settings.
ctx.global.blur : MtBlur [R:all W:pre]
 Global blur of the text itself (fill, gradient, texture, stroke). The shadow has its own blur in shadow.blur_x and shadow.blur_y.
ctx.global.stroke : MtGlobalStroke [R:all W:pre]
 Resolved global stroke settings.
ctx.global.shadow : MtGlobalShadow [R:all W:pre]
 Global shadow settings.
```

### ctx.global.fill

```text
ctx.global.fill.color : MtColor [R:all W:pre]
 Global fill color. Also serves as the gradient start color.
ctx.global.fill.transparent : boolean [R:all W:pre]
 When true, the fill is left out where no individual value is used, both from the text and from the shape of its shadow. The stroke remains.
```

### ctx.global.gradient

```text
ctx.global.gradient.color_space : string [R:all W:pre]
 values=none|okhsv|okhsl|oklab|linear_rgb|srgb|oklch_short|oklch_long
 Gradient mode; none disables the gradient. oklch_short / oklch_long interpolate like CSS oklch with shorter / longer hue. linear_rgb is the space the Inspector shows as sRGB; srgb is accepted as the same value and reads back as linear_rgb.
ctx.global.gradient.type : string [R:all W:pre]
 values=linear|radial|conic
 Gradient type (script-only, default linear): linear (axis along angle), radial (center outward), or conic (clockwise sweep from angle; start_position / end_position map fractions of a full turn, so use 0 and 1 for a full 360-degree sweep).
ctx.global.gradient.radial_fit : string [R:all W:pre]
 values=ellipse|circle
 Radial gradient aspect ratio (script-only, used when type is radial): ellipse fits the bounding box (default) and circle uses half of the longer side.
ctx.global.gradient.end_color : MtColor [R:all W:pre]
 Gradient end color.
ctx.global.gradient.midpoint : number [R:all W:pre]
 unit=unit_interval  range=0..1
 Gradient midpoint in the range 0 to 1 (ignored while stops is set).
ctx.global.gradient.angle : number [R:all W:pre]
 unit=degrees  neutral=0  axis=clockwise_positive  base=0 = left-to-right (+X)
 Gradient angle in degrees for linear and conic types; 0 runs right (+X) and positive rotates clockwise.
ctx.global.gradient.start_position : number [R:all W:pre]
 unit=gradient_position  base=transformed global bounding box; 0.0-1.0 is the standard range
 Gradient start position relative to the transformed text bounding box (or full turn for conic); the standard range is 0 to 1.
ctx.global.gradient.end_position : number [R:all W:pre]
 unit=gradient_position  base=transformed global bounding box; 0.0-1.0 is the standard range
 Gradient end position relative to the transformed text bounding box (or full turn for conic); the standard range is 0 to 1.
ctx.global.gradient.center_x : number [R:all W:pre]
 unit=gradient_position  neutral=0.5  base=bounding box width (0 = left edge, 1 = right edge)
 Horizontal center for radial and conic gradients relative to the transformed text bounding box (script-only, default 0.5).
ctx.global.gradient.center_y : number [R:all W:pre]
 unit=gradient_position  neutral=0.5  axis=y_up  base=bounding box height (0 = bottom edge, 1 = top edge)
 Vertical center for radial and conic gradients relative to the transformed text bounding box; values grow upward (script-only, default 0.5).
ctx.global.gradient.stops : MtGradientStop[] [R:all W:pre]
 Explicit multi-stop array (2 to 128 entries of `{ t = number, v = MtColor }` with non-decreasing `t`; script-only). Entries outside 0 to 1 are interpolated at the edges; `ease` is not supported (rejected in the simulator). Read back read-only; reassign the whole array to update, or assign `nil` to return to two-color mode.
```

### gradient stop entry

```text
gradient stop entry.t : number [R:all read-only]
 unit=gradient_position
 Stop position along the gradient span (finite and non-decreasing; 0 to 1 is the visible span, values outside are interpolated at 0 and 1, coincident `t` creates a hard edge).
gradient stop entry.v : MtColor [R:all read-only]
 Stop color (`r`, `g`, `b` required finite numbers; `a` optional and defaults to 1; each channel clamped to 0 to 1).
```

### ctx.global.stroke

```text
ctx.global.stroke.width : number [R:all W:pre]
 unit=em  min=0  base=font size (1.0 = 1 em)
 Global stroke width.
ctx.global.stroke.gap : number [R:all W:pre]
 unit=em  min=0  base=font size (1.0 = 1 em)
 Resolved global fill-to-stroke gap.
ctx.global.stroke.color : MtColor [R:all W:pre]
 Resolved global stroke color.
ctx.global.stroke.outer_width : number [R:all W:pre]
 unit=em  min=0  base=font size (1.0 = 1 em)
 Outer stroke width.
ctx.global.stroke.outer_color : MtColor [R:all W:pre]
 Outer stroke color.
ctx.global.stroke.order : string [R:all W:pre]
 values=fill_over_stroke|stroke_over_fill|fill_over_stroke_per_character
 Whether fill or stroke is drawn on top. With the fill on top, the stroke of a closed outline (a glyph, or a path ended with Z) is drawn only outside it, even without a visible fill. The stroke of an open shape path is drawn whole over its own fill in every order, or under it with a gap. fill_over_stroke_per_character finishes every pass of one character before the next starts.
ctx.global.stroke.join : string [R:all W:pre]
 values=miter_clip|round|bevel
 Stroke corner join style.
ctx.global.stroke.miter_limit : number [R:all W:pre]
 unit=multiplier  neutral=1  min=1
 Maximum length of sharp miter joins.
```

### ctx.global.shadow

```text
ctx.global.shadow.enabled : boolean [R:all W:pre]
 Whether the global shadow pass is enabled.
ctx.global.shadow.distance : number [R:all W:pre]
 unit=em  base=font size (1.0 = 1 em)
 Global shadow distance, in em (1.0 = one font size). It is measured in each part's own space, so it holds under scale, stretch, rotation and perspective, while the `angle` direction stays fixed on the canvas.
ctx.global.shadow.angle : number [R:all W:pre]
 unit=degrees  neutral=0  axis=clockwise_positive  base=0 = right (+X), 90 = straight DOWN
 Global shadow angle in degrees; 0 casts the shadow to the right and positive rotates clockwise (90 = straight down).
ctx.global.shadow.blur_x : number [R:all W:pre]
 unit=em  neutral=0  range=0..10  base=font size (1.0 = 1 em)
 Global shadow horizontal blur, as a Gaussian sigma in em (1.0 = one font size).
ctx.global.shadow.blur_y : number [R:all W:pre]
 unit=em  neutral=0  range=0..10  base=font size (1.0 = 1 em)
 Global shadow vertical blur, as a Gaussian sigma in em (1.0 = one font size).
ctx.global.shadow.glow : number [R:all W:pre]
 unit=unitless  neutral=0  range=0..10
 Global shadow glow strength. It brightens the blurred shadow into a glow, and a saturated core turns toward white. It has no effect while the shadow is not blurred (0 = no glow).
ctx.global.shadow.color : MtColor [R:all W:pre]
 Resolved global shadow color.
```

### ctx.global.emoji

```text
ctx.global.emoji.offset_x : number [R:all W:pre]
 unit=em  neutral=0  base=font size (1.0 = 1 em)
 Horizontal emoji offset from where the font places it; the advance is unchanged.
ctx.global.emoji.offset_y : number [R:all W:pre]
 unit=em  neutral=0  axis=y_up  base=font size (1.0 = 1 em)
 Vertical emoji offset from where the font places it; positive moves up and the advance is unchanged.
ctx.global.emoji.scale : number [R:all W:pre]
 unit=multiplier  neutral=1  min=0.001
 Emoji size as if set in a font this many times the text size, advance included.
ctx.global.emoji.use_custom_font : boolean [R:all W:pre]
 Whether emoji use font_name instead of the system emoji font.
ctx.global.emoji.font_name : string [R:all W:pre]
 Custom emoji font, one of ctx.fonts; kept but ignored while use_custom_font is false. An unknown name falls back to the system emoji font.
ctx.global.emoji.use_outline : boolean [R:all W:pre]
 Whether emoji are drawn from the custom font's outlines as ordinary characters; only applies while use_custom_font is true. Glyphs without an outline, such as color-only ones, draw nothing.
```

### ctx.global.ruby

```text
ctx.global.ruby.enabled : boolean [R:all W:pre]
 Whether ruby notation (Aozora-style double angle brackets and << >>, including fullwidth forms) is parsed and rendered. When false, notation characters are drawn as ordinary text.
ctx.global.ruby.alignment : string [R:all W:pre]
 values=distribute|center
 Ruby alignment when ruby text is narrower than its base characters: "distribute" applies JIS 1:2:1 spacing and "center" centers without extra gaps.
ctx.global.ruby.position : string [R:all W:pre]
 values=over|under
 Side of the base characters where ruby is placed: "over" places above in horizontal mode or right in vertical mode; "under" places below or left.
ctx.global.ruby.gap : number [R:all W:pre]
 unit=em  neutral=0  base=font size (1.0 = 1 em)
 Distance from the em-box contact position toward the ruby side; positive moves ruby away from the base characters.
ctx.global.ruby.shift : number [R:all W:pre]
 unit=em  neutral=0  base=font size (1.0 = 1 em)
 Shift along the writing direction; positive moves right in horizontal mode and down in vertical mode.
ctx.global.ruby.scale : number [R:all W:pre]
 unit=multiplier  neutral=0.5  range=0.001..30
 Ruby font size as a ratio of the body font size.
ctx.global.ruby.auto_line_spacing : boolean [R:all W:pre]
 Whether multi-line and multi-column spacing automatically adds max(0, ruby.scale + ruby.gap) em to the standard pitch before multiplying by line_spacing whenever non-empty ruby is drawn.
ctx.global.ruby.use_custom_font : boolean [R:all W:pre]
 Whether ruby uses font_name instead of its base character's font.
ctx.global.ruby.font_name : string [R:all W:pre]
 Custom ruby font, one of ctx.fonts; kept but ignored while use_custom_font is false.
ctx.global.ruby.use_color : boolean [R:all W:pre]
 Whether ruby fill color is overridden by color instead of inheriting from the base character.
ctx.global.ruby.color : MtColor [R:all W:pre]
 Ruby fill color used when use_color is true; paints even when Transparent Fill is enabled except for color emoji.
ctx.global.ruby.stroke : boolean [R:all W:pre]
 Whether ruby inherits strokes (inner stroke, outer stroke, and stroke gap) from its base character.
ctx.global.ruby.use_stroke_color : boolean [R:all W:pre]
 Whether ruby inner stroke color is overridden by stroke_color when stroke is true. Ignored while stroke is false.
ctx.global.ruby.stroke_color : MtColor [R:all W:pre]
 Ruby inner stroke color used when both stroke and use_stroke_color are true. Draws nothing when the base character's inner stroke width is zero.
ctx.global.ruby.outer_stroke : boolean [R:all W:pre]
 Whether ruby inherits the outer stroke when stroke is true. Ignored while stroke is false.
ctx.global.ruby.use_outer_stroke_color : boolean [R:all W:pre]
 Whether ruby outer stroke color is overridden by outer_stroke_color when both stroke and outer_stroke are true. Ignored while either is false.
ctx.global.ruby.outer_stroke_color : MtColor [R:all W:pre]
 Ruby outer stroke color used when stroke, outer_stroke, and use_outer_stroke_color are all true. Draws nothing when the base character's outer stroke width is zero.
ctx.global.ruby.shadow : boolean [R:all W:pre]
 Whether ruby casts a shadow (inheriting the global shadow and the base character's individual shadow).
ctx.global.ruby.texture : boolean [R:all W:pre]
 Whether ruby inherits the fill texture from its base character.
```

### ctx.global.morph

```text
ctx.global.morph.enabled : boolean [R:all W:pre]
 Whether Morph is enabled. Writing true morphs even while Enable Morph is off. Morph stays enabled when both texts are empty.
ctx.global.morph.to_text : string [R:all W:pre]
 The end text the start text (ctx.global.text) changes into. Glyphs declared with ctx.glyphs:declare can be used.
ctx.global.morph.progress : number [R:all W:pre]
 unit=unit_interval  range=0..1
 How far the morph has gone: 0 draws the start text and 1 the end text. The same value draws the same shape at any time.
ctx.global.morph.part_area_matching : number [R:all W:pre]
 unit=unit_interval  range=0..1
 Weight of the areas when parts are paired: higher pairs parts of similar area.
ctx.global.morph.same_glyph_priority : number [R:all W:pre]
 unit=unit_interval  range=0..1
 How far apart the same glyphs may be and still pair: a distance of p / (1 - p) characters, and any distance at 1.
ctx.global.morph.side : string [R:layout,path read-only]
 values=from|to
 Which text this OnLayout or OnPath call is for. In the middle of a morph each is called once for "from" and once for "to"; otherwise once, "to" when progress is 1 or more and "from" else. OnPreLayout, which runs once for both, reads nil.
```

### ctx.camera

```text
ctx.camera.target_x : number [R:all W:pre,layout]
 unit=canvas_ratio_position  base=canvas width (0.5 = center)
 Camera target X in host-normalized coordinates.
ctx.camera.target_y : number [R:all W:pre,layout]
 unit=canvas_ratio_position  axis=y_up  base=canvas height (0.5 = center)
 Camera target Y in host-normalized coordinates; values grow upward.
ctx.camera.target_z : number [R:all W:pre,layout]
 unit=canvas_ratio_length  axis=z_into_screen  base=canvas height (0 = the text plane; positive = away from the viewer)
 Camera target depth from the text plane (0 = text plane). Camera moves with target along canvas depth; write an element's z to orbit about it. Elements behind the camera are clipped.
ctx.camera.orbit_x : number [R:all W:pre,layout]
 unit=degrees  neutral=0  axis=camera_orbit  base=+ orbits the camera to the RIGHT around the target (the camera ends up facing left); the right side of the text comes nearer, as with ctx.global.yaw of the same sign
 Horizontal orbit of the camera around the target, in degrees. The camera keeps looking at the target while it moves; x is the screen direction, not a rotation axis.
ctx.camera.orbit_y : number [R:all W:pre,layout]
 unit=degrees  neutral=0  axis=camera_orbit  base=+ orbits the camera UP around the target (the camera ends up facing down); the top of the text comes nearer, as with ctx.global.pitch of the same sign
 Vertical orbit of the camera around the target, in degrees. The camera keeps looking at the target while it moves; y is the screen direction (up), not a rotation axis.
ctx.camera.roll : number [R:all W:pre,layout]
 unit=degrees  neutral=0  axis=camera_roll  base=+ rolls the camera CLOCKWISE about its view; the picture turns counterclockwise, the opposite of an element's rotation
 Lean of the camera about its own view axis, in degrees. Writing a line's rotation here shows that line level; to tilt the picture clockwise, write a negative value.
ctx.camera.perspective : number [R:all W:pre,layout]
 unit=perspective_strength  range=0..5  base=distancePx = f(perspective) * distance_scale * canvas.height; larger = camera closer
 Perspective strength.
ctx.camera.distance_scale : number [R:all W:pre,layout]
 unit=multiplier  neutral=1  min=0.001  base=1 = the distance perspective sets, 2 = twice as far; the lens does not change
 Camera distance multiplier: moves the camera nearer or farther without changing the lens, so things at the target appear at zoom / distance_scale of their size.
ctx.camera.zoom : number [R:all W:pre,layout]
 unit=multiplier  neutral=1  min=0.001
 Camera zoom multiplier.
ctx.camera.lens_shift_x : number [R:all W:pre,layout]
 unit=canvas_ratio_length  neutral=0  base=canvas width
 Horizontal lens shift as a canvas fraction. Positive shifts the whole picture right.
ctx.camera.lens_shift_y : number [R:all W:pre,layout]
 unit=canvas_ratio_length  neutral=0  axis=y_up  base=canvas height
 Vertical lens shift as a canvas fraction. Positive shifts the whole picture up.
```

### ctx.chars[i]

```text
ctx.chars[i].index : integer [R:layout,path read-only]
 One-based character index.
ctx.chars[i].text : string [R:layout,path read-only]
 Text represented by this shaped character cluster.
ctx.chars[i].part_start : integer [R:layout,path read-only]
 One-based global index of this character's first part.
ctx.chars[i].part_count : integer [R:layout,path read-only]
 Number of parts belonging to this character.
ctx.chars[i].line_index : integer [R:layout,path read-only]
 One-based source layout line index.
ctx.chars[i].geometry : MtCharacterGeometry [R:layout,path read-only]
 Base character geometry before script transforms.
ctx.chars[i].offset_x : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  base=canvas width
 Character X offset; 0.5 is no displacement.
ctx.chars[i].offset_y : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  axis=y_up  base=canvas height
 Character Y offset; 0.5 is no displacement and values grow upward.
ctx.chars[i].pivot_x : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  base=canvas width, measured from the character's natural bounds center
 Character pivot X displacement from the character's natural bounds center, in canvas-normalized units; 0.5 means zero displacement.
ctx.chars[i].pivot_y : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  axis=y_up  base=canvas height, measured from the character's natural bounds center
 Character pivot Y displacement from the character's natural bounds center, in canvas-normalized units; 0.5 means zero displacement and values grow upward.
ctx.chars[i].scale : number [R:layout,path W:layout]
 unit=multiplier  neutral=1
 Uniform character scale. It reaches depth too: it scales its parts' z and the depth of what is turned. `0` and negative values are accepted, and a negative value also reverses that z, so what was behind comes to the front.
ctx.chars[i].stretch_x : number [R:layout,path W:layout]
 unit=multiplier  neutral=1  base=horizontal
 Horizontal character stretch. It does not reach depth, and `0` and negative values are accepted.
ctx.chars[i].stretch_y : number [R:layout,path W:layout]
 unit=multiplier  neutral=1  base=vertical
 Vertical character stretch. It does not reach depth, and `0` and negative values are accepted.
ctx.chars[i].rotation : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=clockwise_positive
 Character rotation in degrees. Positive turns clockwise: 90 makes what pointed up point right.
ctx.chars[i].z : number [R:layout,path W:layout]
 unit=canvas_ratio_length  neutral=0  axis=z_into_screen  base=positive = deeper/away from camera
 Character Z position, scaled by the Global scale (not by its stretch). Under a negative Global scale, a positive z comes nearer.
ctx.chars[i].yaw : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=object_yaw  base=+ turns the right edge toward the viewer (-Z)
 Character yaw in degrees, applied inside the character's `rotation`, so a turned character tilts about its own axes.
ctx.chars[i].pitch : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=object_pitch  base=+ turns the top edge toward the viewer (-Z)
 Character pitch in degrees, applied inside the character's `rotation`, so a turned character tilts about its own axes.
ctx.chars[i].opacity : number [R:layout,path W:layout]
 unit=unit_interval  neutral=1  range=0..1
 Character opacity multiplier in the range 0 to 1 applied to the resolved fill, gradient, stroke, and shadow; it is multiplied by `ctx.global.opacity`.
ctx.chars[i].z_index : number [R:layout,path W:layout]
 unit=unitless  neutral=0
 Paint order key of a shape within its layer (shapes only; a text character ignores it): a higher value is drawn later, in front of the lower ones, and equal values keep declaration order. It never moves a shape across the text.
ctx.chars[i].fill : MtIndividualFill [R:layout,path W:layout]
 Individual fill color override.
ctx.chars[i].stroke : MtIndividualStroke [R:layout,path W:layout]
 Individual stroke override.
ctx.chars[i].shadow : MtIndividualShadow [R:layout,path W:layout]
 Individual shadow color and blur override.
ctx.chars[i].texture : MtTexture [R:layout,path W:layout]
 Script-only individual texture override (starts from finalized Global texture, `use = false`).
ctx.chars[i].blur : MtBlur [R:layout,path W:layout]
 Script-only individual text blur override (starts from finalized Global blur amounts, glow, and keep_sharp; `use = false`).
```

### ctx.chars[i].fill / ctx.parts[i].fill / ctx.shapes[i].fill

```text
ctx.chars[i].fill / ctx.parts[i].fill / ctx.shapes[i].fill.use : boolean [R:layout,path W:layout]
 Whether the individual fill color is used instead of the inherited one.
ctx.chars[i].fill / ctx.parts[i].fill / ctx.shapes[i].fill.color : MtColor [R:layout,path W:layout]
 Raw individual fill color.
```

### ctx.chars[i].stroke / ctx.parts[i].stroke / ctx.shapes[i].stroke

```text
ctx.chars[i].stroke / ctx.parts[i].stroke / ctx.shapes[i].stroke.use : boolean [R:layout,path W:layout]
 Whether the individual stroke settings are used instead of the inherited ones.
ctx.chars[i].stroke / ctx.parts[i].stroke / ctx.shapes[i].stroke.width : number [R:layout,path W:layout]
 unit=em  min=0  base=font size (1.0 = 1 em)
 Raw individual stroke width.
ctx.chars[i].stroke / ctx.parts[i].stroke / ctx.shapes[i].stroke.gap : number [R:layout,path W:layout]
 unit=em  min=0  base=font size (1.0 = 1 em)
 Raw individual fill-to-stroke gap.
ctx.chars[i].stroke / ctx.parts[i].stroke / ctx.shapes[i].stroke.color : MtColor [R:layout,path W:layout]
 Raw individual stroke color.
ctx.chars[i].stroke / ctx.parts[i].stroke / ctx.shapes[i].stroke.outer_width : number [R:layout,path W:layout]
 unit=em  min=0  base=font size (1.0 = 1 em)
 Raw individual outer stroke width.
ctx.chars[i].stroke / ctx.parts[i].stroke / ctx.shapes[i].stroke.outer_color : MtColor [R:layout,path W:layout]
 Raw individual outer stroke color.
```

### ctx.chars[i].shadow / ctx.parts[i].shadow / ctx.shapes[i].shadow

```text
ctx.chars[i].shadow / ctx.parts[i].shadow / ctx.shapes[i].shadow.use : boolean [R:layout,path W:layout]
 Whether the individual shadow color and blur are used instead of the inherited ones.
ctx.chars[i].shadow / ctx.parts[i].shadow / ctx.shapes[i].shadow.color : MtColor [R:layout,path W:layout]
 Raw individual shadow color.
ctx.chars[i].shadow / ctx.parts[i].shadow / ctx.shapes[i].shadow.blur_x : number [R:layout,path W:layout]
 unit=em  neutral=0  range=0..10  base=font size (1.0 = 1 em)
 Individual shadow horizontal blur in em; it follows the same use flag as the shadow color. Script-only, so it reads as the frame's shadow blur until a script sets it.
ctx.chars[i].shadow / ctx.parts[i].shadow / ctx.shapes[i].shadow.blur_y : number [R:layout,path W:layout]
 unit=em  neutral=0  range=0..10  base=font size (1.0 = 1 em)
 Individual shadow vertical blur in em; it follows the same use flag as the shadow color. Script-only, so it reads as the frame's shadow blur until a script sets it.
ctx.chars[i].shadow / ctx.parts[i].shadow / ctx.shapes[i].shadow.glow : number [R:layout,path W:layout]
 unit=unitless  neutral=0  range=0..10
 Individual shadow glow strength; it follows the same use flag as the shadow color. Script-only, so it reads as the frame's shadow glow until a script sets it. No effect while the shadow is not blurred.
```

### ctx.parts[i]

```text
ctx.parts[i].index : integer [R:layout,path read-only]
 One-based global part index.
ctx.parts[i].character_index : integer [R:layout,path read-only]
 One-based index of the owning character.
ctx.parts[i].index_in_character : integer [R:layout,path read-only]
 One-based part index within the owning character.
ctx.parts[i].geometry : MtPartGeometry [R:layout,path read-only]
 Base part geometry before script transforms.
ctx.parts[i].offset_x : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  base=canvas width
 Part X offset; 0.5 is no displacement.
ctx.parts[i].offset_y : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  axis=y_up  base=canvas height
 Part Y offset; 0.5 is no displacement and values grow upward.
ctx.parts[i].pivot_x : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  base=canvas width, measured from the part's natural position
 Part pivot X displacement from the part's natural position, in canvas-normalized units; 0.5 means zero displacement.
ctx.parts[i].pivot_y : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  axis=y_up  base=canvas height, measured from the part's natural position
 Part pivot Y displacement from the part's natural position, in canvas-normalized units; 0.5 means zero displacement and values grow upward.
ctx.parts[i].scale : number [R:layout,path W:layout]
 unit=multiplier  neutral=1
 Uniform part scale. `0` and negative values are accepted.
ctx.parts[i].rotation : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=clockwise_positive
 Part rotation in degrees. Positive turns clockwise: 90 makes what pointed up point right.
ctx.parts[i].stretch_x : number [R:layout,path W:layout]
 unit=multiplier  neutral=1  base=horizontal
 Horizontal part stretch. `0` and negative values are accepted.
ctx.parts[i].stretch_y : number [R:layout,path W:layout]
 unit=multiplier  neutral=1  base=vertical
 Vertical part stretch. `0` and negative values are accepted.
ctx.parts[i].z : number [R:layout,path W:layout]
 unit=canvas_ratio_length  neutral=0  axis=z_into_screen  base=positive = deeper/away from camera
 Part Z position, scaled by its character's scale and the Global scale (not by their stretch). When the product of the two scales is negative, a positive z comes nearer.
ctx.parts[i].yaw : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=object_yaw  base=+ turns the right edge toward the viewer (-Z)
 Part yaw in degrees, applied at the part pivot inside the character's rotated space; script-only (no host parameter group backs it, unlike the character equivalent).
ctx.parts[i].pitch : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=object_pitch  base=+ turns the top edge toward the viewer (-Z)
 Part pitch in degrees, applied at the part pivot inside the character's rotated space; script-only (no host parameter group backs it, unlike the character equivalent).
ctx.parts[i].opacity : number [R:layout,path W:layout]
 unit=unit_interval  neutral=1  range=0..1
 Part opacity multiplier in the range 0 to 1, multiplied by the owning character's `opacity` and by `ctx.global.opacity`.
ctx.parts[i].fill : MtIndividualFill [R:layout,path W:layout]
 Individual fill color override.
ctx.parts[i].stroke : MtIndividualStroke [R:layout,path W:layout]
 Script-only individual stroke override (starts from finalized Global stroke fields, `use = false`).
ctx.parts[i].shadow : MtIndividualShadow [R:layout,path W:layout]
 Script-only individual shadow override (starts from finalized Global shadow color/blur/glow, `use = false`).
ctx.parts[i].texture : MtTexture [R:layout,path W:layout]
 Script-only individual texture override (starts from finalized Global texture, `use = false`).
ctx.parts[i].blur : MtBlur [R:layout,path W:layout]
 Script-only individual text blur override (starts from finalized Global blur amounts, glow, and keep_sharp; `use = false`).
```

### ctx.chars[i].geometry

```text
ctx.chars[i].geometry.canvas_origin_x : number [R:layout,path read-only]
 unit=canvas_ratio_position  base=canvas width (0.5 = center)
 Character placement origin X in normalized canvas coordinates (horizontal advance cell start; may differ from the glyph drawing origin when offset by shaping or optical kerning).
ctx.chars[i].geometry.canvas_origin_y : number [R:layout,path read-only]
 unit=canvas_ratio_position  axis=y_up  base=canvas height (0.5 = center)
 Character placement origin Y in normalized canvas coordinates.
ctx.chars[i].geometry.vertical_origin_x : number [R:layout,path read-only]
 unit=canvas_ratio_position  base=canvas width (0.5 = center)
 Vertical-typesetting origin X (column axis) in normalized canvas coordinates.
ctx.chars[i].geometry.vertical_origin_y : number [R:layout,path read-only]
 unit=canvas_ratio_position  axis=y_up  base=canvas height (0.5 = center)
 Vertical-typesetting origin Y (cell top) in normalized canvas coordinates.
ctx.chars[i].geometry.bounds_center_x : number [R:layout,path read-only]
 unit=canvas_ratio_position  base=canvas width (0.5 = center)
 Pre-transform bounds center X (outline box, declared custom-glyph bounds, or blank cell).
ctx.chars[i].geometry.bounds_center_y : number [R:layout,path read-only]
 unit=canvas_ratio_position  axis=y_up  base=canvas height (0.5 = center)
 Pre-transform bounds center Y (outline box, declared custom-glyph bounds, or blank cell).
ctx.chars[i].geometry.bounds_width : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas width
 Pre-transform bounds width (outline box, declared bounds, or blank cell).
ctx.chars[i].geometry.bounds_height : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas height
 Pre-transform bounds height (outline box, declared bounds, or blank cell).
ctx.chars[i].geometry.advance_x : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas width
 Glyph horizontal advance (includes space_width and optical/metrics kerning adjustments; excludes strength-0 kerning, auto_space, tracking, margins; 0 for zero-width space).
ctx.chars[i].geometry.advance_y : number [R:layout,path read-only]
 unit=canvas_ratio_length  axis=y_up  base=canvas height (downward advance is negative)
 Base vertical advance (downward is negative; includes space_width and optical/metrics kerning adjustments including vpal/vkrn; excludes auto_space, tracking, margins; font vertical advance for full-width/vertical-form glyphs, horizontal advance for spaces, outline height + 0.1 em otherwise).
```

### ctx.parts[i].geometry

```text
ctx.parts[i].geometry.local_center_x : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas width, measured from the character's natural bounds center
 Part center X relative to the center of its owning character's natural (pre-transform) ink bounds, normalized by canvas width.
ctx.parts[i].geometry.local_center_y : number [R:layout,path read-only]
 unit=canvas_ratio_length  axis=y_up  base=canvas height, measured from the character's natural bounds center
 Part center Y relative to the center of its owning character's natural (pre-transform) ink bounds, normalized by canvas height and positive upward.
ctx.parts[i].geometry.canvas_center_x : number [R:layout,path read-only]
 unit=canvas_ratio_position  base=canvas width (0.5 = center)
 Part center X in normalized canvas coordinates.
ctx.parts[i].geometry.canvas_center_y : number [R:layout,path read-only]
 unit=canvas_ratio_position  axis=y_up  base=canvas height (0.5 = center)
 Part center Y in normalized canvas coordinates.
ctx.parts[i].geometry.bounds_center_x : number [R:layout,path read-only]
 unit=canvas_ratio_position  base=canvas width (0.5 = center)
 Part ink-bounds center X in normalized canvas coordinates.
ctx.parts[i].geometry.bounds_center_y : number [R:layout,path read-only]
 unit=canvas_ratio_position  axis=y_up  base=canvas height (0.5 = center)
 Part ink-bounds center Y in normalized canvas coordinates.
ctx.parts[i].geometry.bounds_width : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas width
 Part ink-bounds width normalized by canvas width.
ctx.parts[i].geometry.bounds_height : number [R:layout,path read-only]
 unit=canvas_ratio_length  base=canvas height
 Part ink-bounds height normalized by canvas height.
```

### ctx.bounding_box

```text
ctx.bounding_box.enabled : boolean [R:layout,path W:layout]
 Whether the bounding box is drawn.
ctx.bounding_box.draw_top : boolean [R:layout,path W:layout]
 Whether the top edge is drawn.
ctx.bounding_box.draw_bottom : boolean [R:layout,path W:layout]
 Whether the bottom edge is drawn.
ctx.bounding_box.draw_left : boolean [R:layout,path W:layout]
 Whether the left edge is drawn.
ctx.bounding_box.draw_right : boolean [R:layout,path W:layout]
 Whether the right edge is drawn.
ctx.bounding_box.color : MtColor [R:layout,path W:layout]
 Bounding-box stroke color.
ctx.bounding_box.width : number [R:layout,path W:layout]
 unit=font_size_percent  min=0  base=100.0 = one font size
 Bounding-box stroke width.
ctx.bounding_box.fill_enabled : boolean [R:layout,path W:layout]
 Whether the bounding box background is filled.
ctx.bounding_box.fill_color : MtColor [R:layout,path W:layout]
 Bounding-box fill color; its alpha is multiplied by `fill_opacity`.
ctx.bounding_box.fill_opacity : number [R:layout,path W:layout]
 unit=unit_interval  range=0..1
 Bounding-box fill opacity.
ctx.bounding_box.start_cap : string [R:layout,path W:layout]
 values=butt|square|round|round_rev|triangle|triangle_rev
 Bounding-box stroke start cap, for the open end of a path whose sides are not all drawn.
ctx.bounding_box.end_cap : string [R:layout,path W:layout]
 values=butt|square|round|round_rev|triangle|triangle_rev
 Bounding-box stroke end cap, for the open end of a path whose sides are not all drawn.
ctx.bounding_box.margin_x : number [R:layout,path W:layout]
 unit=font_size_percent  base=100.0 = one font size, horizontal
 Horizontal bounding-box margin, added outside the text bounds on each side.
ctx.bounding_box.margin_y : number [R:layout,path W:layout]
 unit=font_size_percent  base=100.0 = one font size, vertical
 Vertical bounding-box margin, added outside the text bounds on each side.
ctx.bounding_box.corner_radius : number [R:layout,path W:layout]
 unit=font_size_percent  min=0  base=100.0 = one font size
 Bounding-box corner radius, used while all four sides are drawn and capped at half the rectangle size.
ctx.bounding_box.fill_offset_x : number [R:layout,path W:layout]
 unit=font_size_percent  base=100.0 = one font size, horizontal
 Horizontal fill offset.
ctx.bounding_box.fill_offset_y : number [R:layout,path W:layout]
 unit=font_size_percent  axis=y_up  base=100.0 = one font size, vertical
 Vertical fill offset.
ctx.bounding_box.stroke_offset_x : number [R:layout,path W:layout]
 unit=font_size_percent  base=100.0 = one font size, horizontal
 Horizontal stroke offset, independent of the fill offset.
ctx.bounding_box.stroke_offset_y : number [R:layout,path W:layout]
 unit=font_size_percent  axis=y_up  base=100.0 = one font size, vertical
 Vertical stroke offset, independent of the fill offset.
```

### ctx.output

```text
ctx.output.separation_enabled : boolean [R:layout,path read-only]
 Host output-separation state.
ctx.output.render_mode : string [R:layout,path read-only]
 values=default|separation_1|separation_2
 Host-selected separation output.
ctx.output.targets_1 : string [R:layout,path read-only]
 Host targets assigned to separation output 1.
ctx.output.targets_2 : string [R:layout,path read-only]
 Host targets assigned to separation output 2.
ctx.output.write_on_style : string [R:layout,path W:layout]
 values=appear|draw_stroke
 How Write On reveals each unit.
ctx.output.write_on_mode : string [R:layout,path W:layout]
 values=character|part
 Write-on unit.
ctx.output.write_on_start : number [R:layout,path W:layout]
 unit=unit_interval  range=0..1
 Start of the normalized visible write-on range from 0 to 1.
ctx.output.write_on_end : number [R:layout,path W:layout]
 unit=unit_interval  range=0..1
 End of the normalized visible write-on range from 0 to 1.
ctx.output.write_on_overlap : number [R:layout,path W:layout]
 unit=unit_interval  range=0..1
 How much units overlap while drawing strokes in Draw Stroke style (1 draws all units together, 0 draws one after another).
ctx.output.write_on_fill : string [R:layout,path W:layout]
 values=fade_in|always_visible
 How fills are shown in Draw Stroke style.
ctx.output.write_on_fill_fade : number [R:layout,path W:layout]
 unit=unit_interval  range=0..1
 Trailing portion of each unit's stroke progress over which its fill fades in when write_on_fill is fade_in.
ctx.output.reorder_parts : boolean [R:layout,path W:layout]
 Whether parts use writing-direction stroke order for drawing and reveal. It has no effect on single-part characters.
ctx.output.manual_order_enabled : boolean [R:layout,path W:layout]
 Whether manual reveal and draw order is enabled.
ctx.output.manual_order_text : string [R:layout,path W:layout]
 Manual character and part order list.
ctx.output.force_disable_3d_projection : boolean [R:layout,path W:layout]
 Final per-frame override that disables 3D projection and ignores all Inspector and keyframed 3D settings. Set true only for an explicitly 2D-only script.
```

### part

```text
part.index : integer [R:path read-only]
 One-based global part index.
part.character_index : integer [R:path read-only]
 One-based index of the owning character.
part.index_in_character : integer [R:path read-only]
 One-based part index within the owning character.
part.line_index : integer [R:path read-only]
 One-based source layout line index.
part.text : string [R:path read-only]
 Text represented by the owning shaped character cluster.
part.path : MtDrawingPath [R:path read-only]
 Mutable path initialized from the original glyph part and committed atomically after OnPath succeeds.
```

### info

```text
info.progress : number [R:layout,path read-only]
 unit=unit_interval
 Normalized position within the filtered set, following the order option.
info.n : integer [R:layout,path read-only]
 One-based counter within the filtered set. Differs from the yielded index whenever a filter is active.
info.count : integer [R:layout,path read-only]
 Number of elements in the filtered set (at least 1).
info.first : boolean [R:layout,path read-only]
 True on the first iteration of the filtered set.
info.last : boolean [R:layout,path read-only]
 True on the last iteration of the filtered set.
info.char : MtCharacter [R:layout,path read-only]
 mt.each_part only: the character owning this part.
info.char_index : integer [R:layout,path read-only]
 mt.each_part only: one-based index of the owning character in ctx.chars.
info.index_in_char : integer [R:layout,path read-only]
 mt.each_part only: one-based part index within the owning character.
```

### ctx.paths

```text
ctx.paths.units_per_em : number [R:path read-only]
 unit=path_units  base=em (always 1000)
 Normalized path coordinate scale. Always 1000 units per em.
ctx.paths:part(index) -> MtPathPart|nil [R:path read-only]
 Lazily get one part by its one-based global part index, or nil when absent.
ctx.paths:character(index) -> MtPathPart[] [R:path read-only]
 Lazily get every part owned by one one-based character index, as an array ordered by global part number.
ctx.paths:shape(number) -> MtPathPart[] [R:path read-only]
 Lazily get the part of one shape by its one-based shape number; the array is empty when no such shape exists. `part`, `character` and `select` reach the text only.
ctx.paths:select(selector) -> MtPathPart[] [R:path read-only]
 Lazily select parts with the character/part selector grammar, ordered by global part index.
```

### mt.mask

```text
mt.mask.from_path(path, options?) -> MtMask [R:all read-only]
 Snapshot a drawing path and shape-style placement into a reusable geometric mask; any phase including top level.
mt.mask.from_elements(source, options?) -> MtMask [R:layout,path read-only]
 Snapshot current characters or shapes in OnLayout or OnPath; dense lists are unioned and include_stroke defaults to true. Source visibility is unchanged.
mt.mask.linear(options) -> MtMask [R:all read-only]
 Create a linear opacity ramp that starts at offset_x/offset_y, runs along angle (the gradient.angle convention) over width em, and is shaped by ease or stops; 2D on the canvas, fixed once created.
mt.mask.radial(options) -> MtMask [R:all read-only]
 Create a radial opacity ramp around offset_x/offset_y that is opaque within inner_radius and clear beyond outer_radius (em), shaped by ease or stops; 2D on the canvas, fixed once created.
```

### mask

```text
mask:intersect(otherMask) -> MtMask [R:all read-only]
 Return a new intersection mask without modifying either operand; accepts one mask.
mask:union(otherMask) -> MtMask [R:all read-only]
 Return a new union mask without modifying either operand; accepts one mask.
mask:subtract(otherMask) -> MtMask [R:all read-only]
 Return a new left-minus-right difference mask without modifying either operand; accepts one mask.
mask:feather(amount_x, amount_y?) -> MtMask [R:all read-only]
 Return a new mask whose edge is blurred by a Gaussian sigma in em (0 to 10, the scale of blur.amount_x; values outside are held to the range); amount_y defaults to amount_x.
```

### ctx.masks

```text
ctx.masks:clip(target, mask) -> nil [R:layout,path read-only]
 Show the target inside the completed mask after its effects; no third argument, overlapping applications are errors.
ctx.masks:cutout(target, mask) -> nil [R:layout,path read-only]
 Show the target outside the completed mask after its effects; no third argument, overlapping applications are errors.
```

### path

```text
path:clear() -> nil [R:all read-only]
 Remove every command from this path.
path:assign(template) -> nil [R:all read-only]
 Replace this path with a copy of any MtDrawingPath, such as an mt.svg_path template or a path made by mt.rect_path.
path:set_svg(source) -> nil [R:all read-only]
 Parse and replace this path from SVG path data in normalized 1000-units-per-em coordinates. Supports M L H V Q T C S Z and arcs A/a (each arc becomes 1 to 4 cubics).
path:move_to(x, y) -> nil [R:all read-only]
 Start a subpath at an absolute normalized local coordinate.
path:line_to(x, y) -> nil [R:all read-only]
 Append a straight line to an absolute normalized local coordinate.
path:quad_to(cx, cy, x, y) -> nil [R:all read-only]
 Append a quadratic Bezier segment.
path:cubic_to(cx1, cy1, cx2, cy2, x, y) -> nil [R:all read-only]
 Append a cubic Bezier segment.
path:close() -> nil [R:all read-only]
 Close the current subpath.
path:bounds() -> number, number, number, number|nil [R:all read-only]
 Return tight path bounds as minimum X, minimum Y, maximum X, and maximum Y; an empty path returns nil.
path:add_rect(options) -> nil [R:all read-only]
 Append a closed rectangle contour (same options as mt.rect_path: required width, height; optional x, y, radius, hole). Fails on read-only mt.svg_path templates.
path:add_circle(options) -> nil [R:all read-only]
 Append a closed circle contour (same options as mt.circle_path: required radius; optional x, y, hole). Fails on read-only mt.svg_path templates.
path:add_ring(options) -> nil [R:all read-only]
 Append a closed ring contour pair (same options as mt.ring_path: required radius, inner_radius; optional x, y, hole). Fails on read-only mt.svg_path templates.
path:add_sector(options) -> nil [R:all read-only]
 Append a closed sector contour (same options as mt.sector_path: required radius, sweep_angle; optional start_angle, inner_radius, x, y, hole). Fails on read-only mt.svg_path templates.
path:map_points(callback) -> nil [R:all read-only]
 Atomically replace every anchor and control point with coordinates returned by a callback while preserving path topology. command_index counts the stored commands, not SVG letters (an SVG arc is stored as 1 to 4 cubics). Limits: 4096 points per path, 16384 per execution.
```

### point

```text
point.index : integer [R:all read-only]
 One-based point index across the path.
point.command_index : integer [R:all read-only]
 One-based logical command index.
point.contour_index : integer [R:all read-only]
 One-based contour index.
point.role : string [R:all read-only]
 values=anchor|control1|control2
 Point role within the logical command.
point.command : string [R:all read-only]
 values=move|line|quad|cubic
 Logical command containing this point.
```

### ctx.glyphs

```text
ctx.glyphs:declare(declaration) -> string [R:pre read-only]
 Declare one custom glyph and return its placeholder; path uses Y-down drawing coordinates, while bounds and advances use Y-up layout coordinates.
ctx.glyphs:set_font_by_range(font_name, first, last?) -> nil [R:pre read-only]
 Assign font_name (from ctx.fonts) to 1-based code points first..last (line breaks counted; last omitted = end) in final ctx.global.text (and ctx.global.morph.to_text when Morph is enabled). Later call wins; unknown font falls back to text font.
ctx.glyphs:set_font_by_text(font_name, text) -> nil [R:pre read-only]
 Assign font_name (from ctx.fonts) to every exact non-overlapping match of text in final ctx.global.text (and ctx.global.morph.to_text when Morph is enabled). Later call wins; no match or unknown font is not an error.
```

### ctx.shapes

```text
ctx.shapes:declare(declaration) -> integer [R:pre read-only]
 Declare one shape ({ path?, layer?, parent?, camera? }) and return its 1-based number. layer: "back" (default) | "front" | "text" (requires camera = "text"); shape bodies always stack above shadows, bounding box, and Keep Sharp light. parent: earlier shape number. camera: "text" or a ctx.cameras:declare() number (omit for 2D; children inherit parent's camera, and naming a different camera or adding one under a 2D parent raises an error).
```

### ctx.shapes[i]

```text
ctx.shapes[i].index : integer [R:layout,path read-only]
 One-based shape number: the one ctx.shapes[number] and ctx.shapes:declare return.
ctx.shapes[i].parent : integer [R:layout,path read-only]
 One-based number of the shape this one is placed relative to, as given to ctx.shapes:declare; 0 when it has no parent.
ctx.shapes[i].camera : integer|string [R:layout,path read-only]
 The camera that projects this shape, as given to ctx.shapes:declare or taken from its parent: "text" for the camera of the text, the one-based number of a shared camera, or 0 when it has none and stays fixed to the canvas.
ctx.shapes[i].offset_x : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  base=canvas width
 Shape X offset; `0.5` is no displacement. A shape left alone appears at the center of the canvas.
ctx.shapes[i].offset_y : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  axis=y_up  base=canvas height
 Shape Y offset; `0.5` is no displacement and values grow upward. A shape left alone appears at the center of the canvas.
ctx.shapes[i].pivot_x : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  base=canvas width, measured from the shape position
 Pivot X displacement from the shape position (the origin of its path), in canvas-normalized units; `0.5` means zero displacement.
ctx.shapes[i].pivot_y : number [R:layout,path W:layout]
 unit=canvas_ratio_displacement  neutral=0.5  axis=y_up  base=canvas height, measured from the shape position
 Pivot Y displacement from the shape position (the origin of its path), in canvas-normalized units; `0.5` means zero displacement and values grow upward.
ctx.shapes[i].scale : number [R:layout,path W:layout]
 unit=multiplier  neutral=1
 Uniform scale; it reaches depth too, so it scales its children's z and keeps a turned child undistorted. `0` and negative values are accepted, and a negative value also reverses its children's z, so what was behind comes to the front.
ctx.shapes[i].stretch_x : number [R:layout,path W:layout]
 unit=multiplier  neutral=1  base=horizontal
 Horizontal shape stretch.
ctx.shapes[i].stretch_y : number [R:layout,path W:layout]
 unit=multiplier  neutral=1  base=vertical
 Vertical shape stretch.
ctx.shapes[i].rotation : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=clockwise_positive
 Shape rotation in degrees. Positive turns clockwise: 90 makes what pointed up point right.
ctx.shapes[i].z : number [R:layout,path W:layout]
 unit=canvas_ratio_length  neutral=0  axis=z_into_screen  base=positive = deeper/away from camera
 Z position along the view direction, in the parent's space, scaled by the parent's scale (not by its stretch). When the product of the ancestors' scales is negative, a positive z comes nearer. Acts only on a shape under a camera (a shared camera, or the text's camera with camera = "text").
ctx.shapes[i].yaw : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=object_yaw  base=+ turns the right edge toward the viewer (-Z)
 Yaw in degrees, applied after pitch and before the in-plane rotation. Acts only on a shape under a camera (a shared camera, or the text's camera with camera = "text").
ctx.shapes[i].pitch : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=object_pitch  base=+ turns the top edge toward the viewer (-Z)
 Pitch in degrees, applied before yaw and the in-plane rotation. Acts only on a shape under a camera (a shared camera, or the text's camera with camera = "text").
ctx.shapes[i].opacity : number [R:layout,path W:layout]
 unit=unit_interval  neutral=1  range=0..1
 Shape opacity multiplier in the range 0 to 1 applied to the resolved fill, gradient, stroke, and shadow.
ctx.shapes[i].z_index : number [R:layout,path W:layout]
 unit=unitless  neutral=0
 Layer draw-order key (default 0; higher = in front, ties keep declaration order; in projected "text" layer, depth comes first; independent of parent).
ctx.shapes[i].fill : MtIndividualFill [R:layout,path W:layout]
 Individual fill color override.
ctx.shapes[i].stroke : MtIndividualStroke [R:layout,path W:layout]
 Individual stroke override.
ctx.shapes[i].shadow : MtIndividualShadow [R:layout,path W:layout]
 Individual shadow color and blur override.
ctx.shapes[i].texture : MtTexture [R:layout,path W:layout]
 Script-only individual texture override (starts from finalized Global texture, `use = false`).
ctx.shapes[i].blur : MtBlur [R:layout,path W:layout]
 Script-only individual text blur override (starts from finalized Global blur amounts, glow, and keep_sharp; `use = false`).
ctx.shapes[i].gradient : MtShapeGradient [R:layout,path W:layout]
 Shape-local fill gradient (linear/radial/conic, optional stops; script-only, reset each frame; default color_space = "none"; follows shape transforms).
ctx.shapes[i].path : MtDrawingPath [R:layout read-only]
 The shape outline in normalized em units around the shape position. It is edited in place, for example with `path:assign`, and returns to the declared path every frame.
```

### ctx.shapes[i].gradient

```text
ctx.shapes[i].gradient.color_space : string [R:layout,path W:layout]
 values=none|okhsv|okhsl|oklab|linear_rgb|srgb|oklch_short|oklch_long
 Shape gradient mode; none (the default) disables it. The other values interpolate the same way ctx.global.gradient.color_space does.
ctx.shapes[i].gradient.type : string [R:layout,path W:layout]
 values=linear|radial|conic
 Shape gradient type: linear (default), radial, or conic. Uses the same conventions as ctx.global.gradient.type.
ctx.shapes[i].gradient.radial_fit : string [R:layout,path W:layout]
 values=ellipse|circle
 Radial gradient aspect ratio on the shape's own bounds: ellipse (default) or circle (half of the longer side).
ctx.shapes[i].gradient.end_color : MtColor [R:layout,path W:layout]
 Shape gradient end color. The start color is the shape's resolved fill color: `fill.color` when `fill.use` is `true`, otherwise the global fill color.
ctx.shapes[i].gradient.midpoint : number [R:layout,path W:layout]
 unit=unit_interval  range=0..1
 Shape gradient midpoint in the range 0 to 1: where the two colors mix half and half (ignored while stops is set).
ctx.shapes[i].gradient.angle : number [R:layout,path W:layout]
 unit=degrees  neutral=0  axis=clockwise_positive  base=0 = left-to-right (+X) of the shape's own path, before its rotation
 Shape gradient angle in degrees on the shape's own path for linear and conic types; 0 runs right (+X) and positive rotates clockwise. It turns with the shape: for a shape with no parent, not mirrored and stretched equally both ways, subtract its `rotation` to keep it on the canvas axes.
ctx.shapes[i].gradient.start_position : number [R:layout,path W:layout]
 unit=gradient_position  base=the bounding box of the shape's own path; 0.0-1.0 is the standard range
 Shape gradient start position relative to the bounding box of the shape's own path (or full turn for conic); the standard range is 0 to 1.
ctx.shapes[i].gradient.end_position : number [R:layout,path W:layout]
 unit=gradient_position  base=the bounding box of the shape's own path; 0.0-1.0 is the standard range
 Shape gradient end position relative to the bounding box of the shape's own path (or full turn for conic); the standard range is 0 to 1.
ctx.shapes[i].gradient.center_x : number [R:layout,path W:layout]
 unit=gradient_position  neutral=0.5  base=the shape's own path width (0 = left edge, 1 = right edge)
 Horizontal center for radial and conic shape gradients relative to the shape's own bounds (default 0.5).
ctx.shapes[i].gradient.center_y : number [R:layout,path W:layout]
 unit=gradient_position  neutral=0.5  axis=y_up  base=the shape's own path height (0 = bottom edge, 1 = top edge)
 Vertical center for radial and conic shape gradients relative to the shape's own bounds; values grow upward (default 0.5).
ctx.shapes[i].gradient.stops : MtGradientStop[] [R:layout,path W:layout]
 Explicit multi-stop array (2 to 128 entries of `{ t = number, v = MtColor }` with non-decreasing `t`; reset to `nil` every frame). Entries outside 0 to 1 are interpolated at the edges; `ease` is not supported (rejected in the simulator). Read back read-only; reassign the whole array to update, or assign `nil` to return to two-color mode.
```

### ctx.cameras

```text
ctx.cameras:declare() -> integer [R:pre read-only]
 Declare one camera in the shared collection and return its one-based number. A camera starts at the default values of the text's camera and is moved by writing ctx.cameras[number] in OnLayout; a shape names it with ctx.shapes:declare({ camera = number }).
```

### ctx.cameras[i]

```text
ctx.cameras[i].target_x : number [R:layout W:layout]
 unit=canvas_ratio_position  base=canvas width (0.5 = center)
 Camera target X in host-normalized coordinates.
ctx.cameras[i].target_y : number [R:layout W:layout]
 unit=canvas_ratio_position  axis=y_up  base=canvas height (0.5 = center)
 Camera target Y in host-normalized coordinates; values grow upward.
ctx.cameras[i].target_z : number [R:layout W:layout]
 unit=canvas_ratio_length  axis=z_into_screen  base=canvas height (0 = the text plane; positive = away from the viewer)
 Camera target depth (default 0); same semantics as ctx.camera.target_z.
ctx.cameras[i].orbit_x : number [R:layout W:layout]
 unit=degrees  neutral=0  axis=camera_orbit  base=+ orbits the camera to the RIGHT around the target (the camera ends up facing left); the right side of the text comes nearer, as with ctx.global.yaw of the same sign
 Horizontal orbit around target (default 0); same semantics as ctx.camera.orbit_x.
ctx.cameras[i].orbit_y : number [R:layout W:layout]
 unit=degrees  neutral=0  axis=camera_orbit  base=+ orbits the camera UP around the target (the camera ends up facing down); the top of the text comes nearer, as with ctx.global.pitch of the same sign
 Vertical orbit around target (default 0); same semantics as ctx.camera.orbit_y.
ctx.cameras[i].roll : number [R:layout W:layout]
 unit=degrees  neutral=0  axis=camera_roll  base=+ rolls the camera CLOCKWISE about its view; the picture turns counterclockwise, the opposite of an element's rotation
 Camera roll around view axis (default 0); same semantics as ctx.camera.roll.
ctx.cameras[i].perspective : number [R:layout W:layout]
 unit=perspective_strength  range=0..5  base=distancePx = f(perspective) * distance_scale * canvas.height; larger = camera closer
 Perspective strength (default 0.5).
ctx.cameras[i].distance_scale : number [R:layout W:layout]
 unit=multiplier  neutral=1  min=0.001  base=1 = the distance perspective sets, 2 = twice as far; the lens does not change
 Camera distance multiplier (default 1); same semantics as ctx.camera.distance_scale.
ctx.cameras[i].zoom : number [R:layout W:layout]
 unit=multiplier  neutral=1  min=0.001
 Camera zoom multiplier.
ctx.cameras[i].lens_shift_x : number [R:layout W:layout]
 unit=canvas_ratio_length  neutral=0  base=canvas width
 Horizontal lens shift as a canvas fraction. Positive shifts the whole picture right.
ctx.cameras[i].lens_shift_y : number [R:layout W:layout]
 unit=canvas_ratio_length  neutral=0  axis=y_up  base=canvas height
 Vertical lens shift as a canvas fraction. Positive shifts the whole picture up.
```

### ctx.global.blur / ctx.chars[i].blur / ctx.parts[i].blur / ctx.shapes[i].blur

```text
ctx.chars[i].blur / ctx.parts[i].blur / ctx.shapes[i].blur.use : boolean [R:layout,path W:layout]
 Whether this element's own blur is used instead of the inherited one. Not present on ctx.global (writing ctx.global.blur.use raises an error).
ctx.global.blur / ctx.chars[i].blur / ctx.parts[i].blur / ctx.shapes[i].blur.amount_x : number [R:all W:pre,layout]
 unit=em  neutral=0  range=0..10  base=font size (1.0 = 1 em)
 Horizontal blur of the text, as a Gaussian sigma in em (1.0 = one font size). 0 leaves the horizontal edges sharp.
ctx.global.blur / ctx.chars[i].blur / ctx.parts[i].blur / ctx.shapes[i].blur.amount_y : number [R:all W:pre,layout]
 unit=em  neutral=0  range=0..10  base=font size (1.0 = 1 em)
 Vertical blur of the text, as a Gaussian sigma in em (1.0 = one font size). 0 leaves the vertical edges sharp.
ctx.global.blur / ctx.chars[i].blur / ctx.parts[i].blur / ctx.shapes[i].blur.glow : number [R:all W:pre,layout]
 unit=unitless  neutral=0  range=0..10
 Glow strength of the blurred text: it brightens the blur into a glow, and a saturated core turns toward white. It has no effect while the text is not blurred (0 = no glow).
ctx.global.blur / ctx.chars[i].blur / ctx.parts[i].blur / ctx.shapes[i].blur.keep_sharp : boolean [R:all W:pre,layout]
 Whether the element stays sharp while its blur and glow become a light around it: the blurred, glowing light stacks above shadows and the bounding box and underneath every character and shape body. It has no effect while the element is not blurred.
```

### ctx.global.texture / ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture

```text
ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture.use : boolean [R:layout,path W:layout]
 Whether this element's own texture is used instead of the inherited one. Not present on ctx.global (writing ctx.global.texture.use raises an error).
ctx.global.texture / ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture.type : string [R:all W:pre,layout]
 values=none|water_droplet|air_cushion|glitter|iridescent|faceted|stained_glass|metallic|metallic_2|stripe|colored_pencil|halftone|halftone_diamond|prism_foil|neon_contour|liquid_marble|caustics|magma|embroidery|opal|pixel_art|resin_charm
 Fill material; none paints the plain fill.
ctx.global.texture / ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture.p1 : number [R:all W:pre,layout]
 unit=unitless
 Material slot 1, 0..1; meaning per texture.type in the Textures section.
ctx.global.texture / ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture.p2 : number [R:all W:pre,layout]
 unit=unitless
 Material slot 2, 0..1; meaning per texture.type in the Textures section.
ctx.global.texture / ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture.p3 : number [R:all W:pre,layout]
 unit=unitless
 Material slot 3, 0..1; meaning per texture.type in the Textures section.
ctx.global.texture / ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture.p4 : number [R:all W:pre,layout]
 unit=unitless
 Material slot 4, an angle in degrees for most types; meaning per texture.type in the Textures section.
ctx.global.texture / ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture.p5 : number [R:all W:pre,layout]
 unit=unitless
 Material slot 5, read only by some types; meaning per texture.type in the Textures section.
ctx.global.texture / ctx.chars[i].texture / ctx.parts[i].texture / ctx.shapes[i].texture.color : MtColor [R:all W:pre,layout]
 Material color; its role per texture.type is in the Textures section (default: tints the added light, white = none).
```

### color value

```text
color value.r : number [R:all W:pre,layout]
 unit=unit_interval  range=0..1
 Red channel in the range 0 to 1.
color value.g : number [R:all W:pre,layout]
 unit=unit_interval  range=0..1
 Green channel in the range 0 to 1.
color value.b : number [R:all W:pre,layout]
 unit=unit_interval  range=0..1
 Blue channel in the range 0 to 1.
color value.a : number [R:all W:pre,layout]
 unit=unit_interval  range=0..1
 Alpha channel in the range 0 to 1.
```

## 14. mt.* utility reference

Utility entries in this section are readable in every callback; object methods follow their annotated phases. Signatures list parameter names only.

### mt.*

```text
mt.ease : MtEase
 Easing function namespace.
mt.color : MtColorUtilities
 Color construction and interpolation namespace.
mt.shadow : MtShadowUtilities
 Shadow inheritance helper namespace.
mt.blur : MtBlurUtilities
 Text blur inheritance helper namespace.
mt.stroke : MtStrokeUtilities
 Stroke inheritance helper namespace.
mt.texture : MtTextureUtilities
 Texture inheritance helper namespace.
mt.layout : MtLayoutUtilities
 Layout and typesetting helper namespace.
mt.path : MtPathUtilities
 Closed-form motion path evaluation namespace.
mt.svg_path(source, optionsOrSourceUnitsPerEm?) -> MtDrawingPath
 Compile SVG path data into an immutable normalized template. Accepts source units per em, or { view_box, em_scale } where em_scale 1.0 fits the view box to one em. Supports M L H V Q T C S Z and arcs A/a (each arc becomes 1 to 4 cubics).
mt.mask : MtMaskUtilities
 Create independent immutable masks from contours or opacity ramps; compose them before applying with ctx.masks.
mt.drawing_path() -> MtDrawingPath
 Create an empty mutable drawing path in normalized 1000-units-per-em local coordinates.
mt.rect_path(options) -> MtDrawingPath
 Create a mutable rectangle path (required width, height; optional x, y, radius, hole; path units, Y-down).
mt.circle_path(options) -> MtDrawingPath
 Create a mutable circle path (required radius; optional x, y, hole; path units, Y-down).
mt.ring_path(options) -> MtDrawingPath
 Create a mutable ring path (required radius, inner_radius; optional x, y, hole; path units, Y-down).
mt.sector_path(options) -> MtDrawingPath
 Create a mutable sector/annular-sector path (required radius, sweep_angle; optional start_angle, inner_radius, x, y, hole; path units, Y-down).
mt.timeline : MtTimelineUtilities
 Timeline progress and interpolation namespace.
mt.text : MtTextUtilities
 UTF-8 safe text processing namespace.
mt.target : MtTargetUtilities
 Character and part selection-string namespace.
mt.CHAR : integer
 Character kind flag for target and order entries; combine it with a one-based character index.
mt.PART : integer
 Part kind flag for target and order entries; combine it with a one-based global part index.
mt.NOT : integer
 Exclusion flag reserved for target entries; mt.order_text rejects it.
mt.clamp(value, low, high) -> number
 Clamp a value into a range.
mt.saturate(value) -> number
 Clamp a value to the range 0 through 1.
mt.lerp(from, to, t) -> number
 Linearly interpolate between two values.
mt.inverse_lerp(from, to, value) -> number
 Return the interpolation factor of a value between two endpoints.
mt.remap(value, inLow, inHigh, outLow, outHigh, clamped?) -> number
 Map a value between ranges.
mt.wrap(value, boundaryA, boundaryB) -> number
 Wrap a value into the half-open interval between two boundaries, regardless of their order.
mt.lerp_angle(from, to, t) -> number
 Interpolate degrees along the shortest angular path.
mt.distribute(index, count) -> number
 Map a one-based index evenly across 0 through 1.
mt.order_text(entries) -> string
 Convert encoded character and part indices into validated manual-order text while preserving input order.
mt.each_char(ctx, options?) -> function
 Iterate shaped characters (yields index, character, reusable info). Options: from, to, line, order ('asc'|'desc'|'center'|'random'), seed.
mt.each_part(ctx, options?) -> function
 Iterate shaped parts (yields index, part, reusable info with char/char_index/index_in_char). Adds from_char and to_char filters to each_char options.
mt.falloff(distance, radius) -> number
 Smooth bell-shaped influence weight: 1 at the center, easing toward 0 with distance.
mt.polar_offset_2d(angleDegrees, radius) -> number, number
 Converts a polar direction (degrees) and radius into a Y-up canvas offset pair, ready to add to offset_x and offset_y.
mt.direction_to_rotation_2d(dx, dy, aspectRatio?) -> number
 Converts an equally scaled Y-up vector to clockwise degrees in [-180, 180]; zero vector returns 0. Optional aspectRatio scales X (default 1); pass ctx.canvas.aspect_ratio for width/height normalized deltas.
mt.smoothstep(edge0, edge1, value) -> number
 Smooth Hermite transition across a range.
mt.cycle(t, period) -> number
 Repeating 0 to 1 ramp.
mt.pingpong(t, period) -> number
 Repeating 0 to 1 to 0 motion.
mt.stagger(time, index, delay, duration) -> number
 Per-index staggered progress in the range 0 to 1.
mt.stagger_progress(progress, position, span) -> number
 Spread an existing normalized progress across element positions while ensuring every element finishes at progress 1.
mt.keyframes(keys, time) -> number|color
 Closed-form piecewise keyframe interpolation over number or color keys with optional per-segment easing.
mt.stagger_pattern(time, index, count, pattern, delay, duration, seed?) -> number
 Staggered progress with configurable directional patterns. 'random' assigns a duplicate-free shuffled rank, so delays stay evenly spaced.
mt.random(seed, index, channel?) -> number
 Stable order-independent random value with an optional named channel.
mt.random_range(seed, index, low, high, channel?) -> number
 Stable random value in a requested range with an optional named channel.
mt.distributed_random(seed, index, count, low, high, channel?) -> number
 Assign one of count evenly spaced values in a stable seeded permutation.
mt.noise1(x, seed?) -> number
 Deterministic smooth one-dimensional value noise.
mt.noise2(x, y, seed?) -> number
 Deterministic smooth two-dimensional value noise.
mt.spring(t, frequency, damping) -> number
 Damped oscillation from 1 toward 0 (may go negative while overshooting). Intended for residual displacement, not raw 0-1 progress.
mt.wave(t, frequency, phase?) -> number
 Sine wave shorthand.
mt.wave_square(t, frequency, phase?) -> number
 Square wave shorthand (returns -1.0 or 1.0).
mt.wave_triangle(t, frequency, phase?) -> number
 Triangle wave shorthand.
mt.wave_sawtooth(t, frequency, phase?) -> number
 Sawtooth wave shorthand.
mt.wiggle(time, frequency, amplitude, octaves?, seed?) -> number
 Deterministic layered value-noise wiggle; amplitude is the first octave's amplitude, not the summed maximum.
mt.bounce_y(paramsOrT, groundY, startY, gravity, restitution, startVelocity, squashStrength, stretchStrength, flexibility, damping) -> table|number
 Closed-form 1D ballistic bounce calculation against a ground plane with continuous Squash & Stretch.
mt.bounce_x(paramsOrT, wallX, startX, acceleration, restitution, startVelocity, squashStrength, stretchStrength, flexibility, damping) -> table|number
 Closed-form 1D ballistic bounce calculation against a vertical wall plane with continuous Squash & Stretch.
mt.bounce_ground(ctx, item, groundY, config?) -> table
 Convenience API: Bounces a character or part item against a ground line, moving it with its offset and multiplying its stretch_x and stretch_y by the squash and stretch.
mt.bounce_wall(ctx, item, wallX, config?) -> table
 Convenience API: Bounces a character or part item against a wall line, moving it with its offset and multiplying its stretch_x and stretch_y by the squash and stretch.
mt.impact_squash(params) -> number, number, number
 Closed-form squash-and-stretch impulse for collision events.
mt.projectile_2d(paramsOrT, speed?, angleDegrees?, gravity?, spin?, drag?) -> table|number
 Closed-form 2D ballistic flight from a launch velocity under gravity, with optional spin and drag.
mt.friction_decay(t, speed, friction) -> number, number
 Closed-form exponential deceleration: distance travelled and remaining speed under friction.
```

### mt.color.*

```text
mt.color.resolve_fill(ctx, target, options?) -> MtColor, string, number
 Resolve the fill color, mode and object opacity of a character or part. With no options this is the final fill; options.level stops the inheritance at an earlier tier.
mt.color.lerp(from, to, t) -> MtColor
 Interpolate two RGBA color tables.
mt.color.from_hsv(hue, saturation, value, alpha?) -> MtColor
 Create an RGBA color from normalized HSV components.
mt.color.with_alpha(color, alpha) -> MtColor
 Copy a color while replacing its alpha channel.
mt.color.from_oklch(lightness, chroma, hue, alpha?) -> MtColor
 Create an RGBA color from OKLCH components (hue in [0, 1) turns).
mt.color.from_oklab(lightness, aAxis, bAxis, alpha?) -> MtColor
 Create an RGBA color from OKLab components.
mt.color.to_oklab(color) -> { lightness, a, b, alpha }
 Convert an RGBA color to { lightness, a, b, alpha } OKLab components.
mt.color.to_oklch(color) -> { lightness, chroma, hue, alpha }
 Convert an RGBA color to { lightness, chroma, hue, alpha } OKLCH components.
mt.color.from_okhsv(hue, saturation, value, alpha?) -> MtColor
 Create an RGBA color from gamut-normalized OKHSV components. value = 1.0 gives the most vivid color of that hue and saturation, not white: to tint toward white or black use mt.color.from_okhsl.
mt.color.to_okhsv(color) -> { hue, saturation, value, alpha }
 Convert an RGBA color to { hue, saturation, value, alpha } OKHSV components.
mt.color.from_okhsl(hue, saturation, lightness, alpha?) -> MtColor
 Create an RGBA color from gamut-normalized OKHSL components. lightness = 1.0 is pure white and 0.0 is black: use this one for lightness changes.
mt.color.to_okhsl(color) -> { hue, saturation, lightness, alpha }
 Convert an RGBA color to { hue, saturation, lightness, alpha } OKHSL components.
mt.color.lerp_oklab(from, to, t) -> MtColor
 Interpolate two RGBA colors in OKLab space.
mt.color.lerp_oklch(from, to, t, hueMethod?) -> MtColor
 Interpolate two RGBA colors in OKLCH space along the short (default) or long hue path.
mt.color.lerp_okhsv(from, to, t) -> MtColor
 Interpolate two RGBA colors in OKHSV space along the shortest hue path.
mt.color.lerp_okhsl(from, to, t) -> MtColor
 Interpolate two RGBA colors in OKHSL space along the shortest hue path.
```

### mt.shadow.*

```text
mt.shadow.resolve(ctx, target, options?) -> MtResolvedShadow
 Resolve the shadow (color, blur_x, blur_y in em, and glow) of a character or part. With no options this is the final shadow it is drawn with; options.level stops the inheritance at an earlier tier. shadow.use switches color, blur and glow together, so to override one of them read the tier above and write the other back.
```

### mt.blur.*

```text
mt.blur.resolve(ctx, target, options?) -> MtResolvedBlur
 Resolve the blur of the text itself (amount_x and amount_y in em, glow, and keep_sharp) of a character or part. With no options this is the final blur; options.level stops the inheritance at an earlier tier.
```

### mt.stroke.*

```text
mt.stroke.resolve(ctx, target, options?) -> MtResolvedStroke
 Resolve the stroke (width, gap, color, outer_width and outer_color) of a character or part. With no options this is the final stroke; options.level stops the inheritance at an earlier tier. order, join and miter_limit exist only on ctx.global.stroke.
```

### mt.texture.*

```text
mt.texture.resolve(ctx, target, options?) -> MtResolvedTexture
 Resolve the texture (type, p1 to p5 and color) of a character or part. With no options this is the final texture; options.level stops the inheritance at an earlier tier.
```

### mt.ease.*

```text
mt.ease.linear(t) -> number
 Apply linear easing.
mt.ease.in_quad(t) -> number
 Apply in_quad easing.
mt.ease.out_quad(t) -> number
 Apply out_quad easing.
mt.ease.in_out_quad(t) -> number
 Apply in_out_quad easing.
mt.ease.in_cubic(t) -> number
 Apply in_cubic easing.
mt.ease.out_cubic(t) -> number
 Apply out_cubic easing.
mt.ease.in_out_cubic(t) -> number
 Apply in_out_cubic easing.
mt.ease.in_quart(t) -> number
 Apply in_quart easing.
mt.ease.out_quart(t) -> number
 Apply out_quart easing.
mt.ease.in_out_quart(t) -> number
 Apply in_out_quart easing.
mt.ease.in_sine(t) -> number
 Apply in_sine easing.
mt.ease.out_sine(t) -> number
 Apply out_sine easing.
mt.ease.in_out_sine(t) -> number
 Apply in_out_sine easing.
mt.ease.in_circ(t) -> number
 Apply in_circ easing.
mt.ease.out_circ(t) -> number
 Apply out_circ easing.
mt.ease.in_out_circ(t) -> number
 Apply in_out_circ easing.
mt.ease.in_expo(t) -> number
 Apply in_expo easing.
mt.ease.out_expo(t) -> number
 Apply out_expo easing.
mt.ease.in_out_expo(t) -> number
 Apply in_out_expo easing.
mt.ease.in_back(t) -> number
 Apply in_back easing.
mt.ease.out_back(t) -> number
 Apply out_back easing.
mt.ease.in_out_back(t) -> number
 Apply in_out_back easing.
mt.ease.in_elastic(t) -> number
 Apply in_elastic easing.
mt.ease.out_elastic(t) -> number
 Apply out_elastic easing.
mt.ease.in_out_elastic(t) -> number
 Apply in_out_elastic easing.
mt.ease.in_bounce(t) -> number
 Apply in_bounce easing.
mt.ease.out_bounce(t) -> number
 Apply out_bounce easing.
mt.ease.in_out_bounce(t) -> number
 Apply in_out_bounce easing.
mt.ease.cubic_bezier(x1, y1, x2, y2, t) -> number
 Apply a CSS-compatible cubic Bezier easing curve.
```

### mt.layout.*

```text
mt.layout.flow_scaled(ctx, options?) -> void
 Reflow lines after per-character scale/stretch/rotation changes by adding offset deltas (preserves baseline and earlier offsets; call once per frame; supports rotation="2d"|"3d").
mt.layout.place_2d(ctx, item, canvasX, canvasY) -> number, number
 Place a character, part, or shape anchor at pre-3D canvas position (canvasX, canvasY), updating offset_x/offset_y through its full 2D parent hierarchy.
mt.layout.get_canvas_position_2d(ctx, item) -> number, number
 Calculates the exact current pre-3D canvas position (canvasX, canvasY) of a character, part or shape anchor.
mt.layout.radial_distance(ctx, canvasX, canvasY, centerX?, centerY?) -> number
 Aspect-corrected distance from a canvas point to the center of a radial effect.
mt.layout.canvas_to_offset_2d(ctx, item, canvasX, canvasY) -> number, number
 Calculates the offset_x and offset_y that place a character, part or shape anchor at a pre-3D canvas position (canvasX, canvasY), as place_2d places it, without mutating item properties.
mt.layout.measure_bounds_2d(ctx, targets?, targetType?, space?) -> table|nil
 Return pre-3D axis-aligned 2D bounds of targets (default: all characters/parts). space: "canvas" | "before_global_rotation".
mt.layout.queue_on_path(ctx, path, options?) -> number[]
 Distributes characters or parts along an arc-length path in reading order, spaced by their own natural advances, and returns the normalized distance ratio each item occupies.
mt.layout.group_by_line(ctx) -> MtLayoutLineGroup[]
 Groups shaped characters by line_index in reading order; vertical-writing lines represent columns.
mt.layout.pivot_at_2d(ctx, item, anchor) -> void
 Sets a semantic 2D bounds or writing-origin pivot on a character or part while preserving its current pre-3D pose.
mt.layout.canvas_to_screen(ctx, item, canvasX, canvasY, z?) -> number, number
 Where a point of an element's space lands on the screen through the element's camera: the point is a pre-3D canvas position (as place_2d takes) and a depth (as item.z), and the result is a canvas position. A character or part uses the text's camera; a shape uses the camera it names.
mt.layout.screen_scale(ctx, item, canvasX, canvasY, z?) -> number
 How many times its size something facing the camera appears at a point of an element's space: the focal length over the depth from the camera. 1 on the canvas plane under the default camera.
mt.layout.above_on_screen(ctx, item, canvasX, canvasY, rise, z?) -> number, number, number
 The point rise canvas heights above a foot point toward the top of the screen, at the foot's distance from the camera, as a pre-3D canvas position and a depth in the element's space, ready for place_2d and item.z.
mt.layout.face_camera(ctx, itemOrItems, options?) -> void
 Turn an element, or a list of elements as one board, to face its camera (a billboard), writing rotation, yaw, pitch, the offsets and z. One element turns where it is placed; a list keeps how its elements lay on the canvas, standing on a foot.
mt.layout.match_pose(ctx, destination, source, options?) -> void
 Copy the current pose from a source character or part to a compatible destination, with em-based position deltas following the complete source-local pose hierarchy. match_bounds falls back from empty ink bounds to the logical character cell.
```

### mt.path.*

```text
mt.path.bezier(p0, p1, p2, p3, t) -> number, number, number, number
 Evaluates a point and its tangent (raw derivative, not normalized) on a cubic Bezier curve defined by 4 control points.
mt.path.catmull_rom(points, t) -> number, number, number, number
 Evaluates a point and its tangent (raw derivative, not normalized) on a Catmull-Rom spline through an array of points; t is normalized over the whole path (0 at the first point, 1 at the last).
mt.path.arc_length(points, aspectRatio?, options?) -> MtArcLengthPath
 Builds an arc-length parameterized path from control points so items can be placed by distance instead of by curve parameter t. Returns an MtArcLengthPath exposing length() and at_distance(distanceRatio). The only options key is kind. The Simulator rejects unknown keys and numeric strings.
```

### path:*

```text
path:length() -> number
 Total path length in aspect-corrected canvas units. Called with a colon, as path:length().
path:at_distance(distanceRatio) -> number, number, number
 Position and heading at a normalized distance along the path, where 0 is the start and 1 is the end, measured by distance rather than by curve parameter. Returns x, y, and a heading in degrees already converted to the screen convention. Called with a colon, as path:at_distance(ratio).
```

### mt.timeline.*

```text
mt.timeline.progress(ctx, fallbackDuration?) -> number
 Returns the host timeline progress, falling back to a looping progress if unavailable.
mt.timeline.duration(ctx, fallbackDuration?) -> number
 Returns a finite positive host clip duration, or a fallback when no usable host duration is available.
mt.timeline.remaining(ctx, fallbackDuration?) -> number
 Remaining seconds until the clip end, using a looping fallback duration when the host timeline is unavailable.
mt.timeline.intro_outro_seconds(ctx, introSeconds, outroSeconds, fallbackDuration?) -> number, number
 Real-time intro and outro progress anchored to the clip head and tail, compressed proportionally when the clip is shorter than the requested seconds.
mt.timeline.window_progress(ctx, start, duration) -> number
 Returns linear progress through a context-local time window, clamped to 0 before the window and 1 after it.
mt.timeline.chain(ctx, initialValue, segments, options?) -> any
 Evaluates duration-based pure-function segments with a segment-local context, passing each completed segment's final return value to the next and supporting fixed or remaining-span holds.
mt.timeline.window_ctx(ctx, start, duration) -> table
 Creates a derived context whose time, frame, duration, and progress are remapped to a clamped local time window.
```

### mt.target.*

```text
mt.target.chars(ctx, specification, options?) -> integer[]
 Resolve a selector string (c3, p2, 5, 2-4, !c1; bare number = character) to ascending character indices. options.empty: "none" | "all".
mt.target.parts(ctx, specification, options?) -> integer[]
 Resolve a selector string (c3, p2, 5, 2-4, !c1; bare number = part) to ascending global part indices. options.empty: "none" | "all".
```

### mt.text.*

```text
mt.text.slice(text, startChar, endChar?) -> string
 Slice a UTF-8 string by code-point indices; this is not grapheme-cluster aware.
mt.text.classify(text) -> string
 Classifies the first Unicode code point of a text cluster as Japanese script, punctuation, Latin, digit, space, or other.
```

## 15. mt.* full reference

Per-function argument types, units, defaults, permitted values and error
conditions. Jump to a function's `#### ` heading when you know its name;
start from Index by Purpose when you only know the goal. Do not read end to end.

### Index by Purpose

- Value constraints and range mapping : `mt.clamp` / `mt.saturate` / `mt.remap` / `mt.wrap`
- Interpolation and keyframes : `mt.lerp` / `mt.inverse_lerp` / `mt.lerp_angle` / `mt.smoothstep` / `mt.keyframes`
- Progress distribution (domino, cascade, typewriter) : `mt.distribute` / `mt.stagger` / `mt.stagger_progress` / `mt.stagger_pattern` / `mt.each_char` / `mt.each_part`
- Manual drawing and Write On order : `mt.order_text` / `mt.CHAR` / `mt.PART` / `mt.NOT`
- Distance-based influence (wavefront, shine, ripple, shockwave) : `mt.falloff`
- Deterministic random values and noise (scatter, camera shake, tremor) : `mt.random` / `mt.random_range` / `mt.distributed_random` / `mt.noise1` / `mt.noise2` / `mt.wiggle`
- Cycles and springs (floating, harmonic wave, damped oscillation) : `mt.cycle` / `mt.pingpong` / `mt.wave` / `mt.wave_square` / `mt.wave_triangle` / `mt.wave_sawtooth` / `mt.spring`
- Displacement from polar coordinates (radial scatter, orbit, explosion) : `mt.polar_offset_2d`
- Rotation from a direction vector, with optional aspect correction : `mt.direction_to_rotation_2d`
- Physical motion (ballistic trajectory, ground bounce, friction decay) : `mt.bounce_y` / `mt.bounce_x` / `mt.bounce_ground` / `mt.bounce_wall` / `mt.impact_squash` / `mt.projectile_2d` / `mt.friction_decay`
- Color (hue shift, interpolation, perceptually uniform) : `mt.color.resolve_fill` / `mt.color.from_*` / `mt.color.to_*` / `mt.color.lerp*` / `mt.color.with_alpha`
- Resolved shadow, blur, stroke and texture of an element (read the value inherited from a higher tier) : `mt.shadow.resolve` / `mt.blur.resolve` / `mt.stroke.resolve` / `mt.texture.resolve`
- Easing : `mt.ease.*`
- Reflow and line grouping : `mt.layout.flow_scaled` / `mt.layout.group_by_line`
- Canvas position, distance, and pivot : `mt.layout.place_2d` / `mt.layout.get_canvas_position_2d` / `mt.layout.canvas_to_offset_2d` / `mt.layout.radial_distance` / `mt.layout.pivot_at_2d` / `mt.layout.match_pose`
- Bounds after 2D transforms : `mt.layout.measure_bounds_2d`
- Camera: screen positions, apparent size, and facing the camera (billboard) : `mt.layout.canvas_to_screen` / `mt.layout.screen_scale` / `mt.layout.above_on_screen` / `mt.layout.face_camera`
- Alignment on paths : `mt.layout.queue_on_path`
- Motion paths : `mt.path.bezier` / `mt.path.catmull_rom` / `mt.path.arc_length`
- Path creation and editing : `mt.svg_path` / `mt.drawing_path` / `path:*`
- Basic shape paths : `mt.rect_path` / `mt.circle_path` / `mt.ring_path` / `mt.sector_path`
- UTF-8 text processing : `mt.text.slice` / `mt.text.classify`
- Character and part selection strings : `mt.target.chars` / `mt.target.parts`
- Clip time : `mt.timeline.progress` / `mt.timeline.duration` / `mt.timeline.remaining` / `mt.timeline.intro_outro_seconds` / `mt.timeline.window_progress` / `mt.timeline.window_ctx` / `mt.timeline.chain`
- Masks : `mt.mask.from_path` / `mt.mask.from_elements` / `mt.mask.linear` / `mt.mask.radial` / `mask:*`

### 1. Value Constraints and Range Mapping

#### `mt.clamp(value, low, high)`

Constrains a value to the closed interval `[low, high]`.

ARGS
- `value` (`number`) Value to constrain
- `low` (`number`) Lower bound
- `high` (`number`) Upper bound

RET
- `number` -- Constrained value

#### `mt.saturate(value)`

Shorthand for `mt.clamp(value, 0.0, 1.0)`. Use it to keep progress or alpha values within 0-1.

ARGS
- `value` (`number`) Value to constrain to 0-1

RET
- `number` 0-1 -- Value constrained to 0-1

#### `mt.remap(value, inLow, inHigh, outLow, outHigh, clamped?)`

Maps a value from an input interval to an output interval. Use it for general interval conversions, such as converting seconds into progress.

ARGS
- `value` (`number`) Value to convert
- `inLow` / `inHigh` (`number`) Input interval
- `outLow` / `outHigh` (`number`) Output interval
- `clamped` (`boolean` default `false`) If `true`, constrains the input position to 0-1 before conversion

RET
- `number` -- Converted value

ERRORS

- `inLow == inHigh` : Avoid zero-width input intervals (divides by zero and returns `nan`/`inf` without throwing)

#### `mt.wrap(value, boundaryA, boundaryB)`

Wraps a value within the half-open interval
`[min(boundaryA, boundaryB), max(boundaryA, boundaryB))`.
The boundaries may be specified in either order. Use it to make angles or hues periodic.

ARGS
- `value` (`number`) Value to wrap
- `boundaryA` (`number`) One boundary that defines the interval
- `boundaryB` (`number`) The other boundary that defines the interval

RET
- `number` -- Wrapped value

ERRORS

If both boundaries are equal, the function returns that boundary value.

### 2. Interpolation and Keyframes

#### `mt.lerp(from, to, t)`

Linearly interpolates from `from` to `to`.

ARGS
- `from` (`number`) Value when `t = 0`
- `to` (`number`) Value when `t = 1`
- `t` (`number`) Interpolation factor. It is not clamped, so values outside 0-1 produce extrapolation

RET
- `number` Same as the input values -- `from + (to - from) * t`

#### `mt.inverse_lerp(from, to, value)`

The inverse of `mt.lerp`. Returns the position of `value` within the interval `[from, to]` as an interpolation factor.

ARGS
- `from` (`number`) Start of the interval corresponding to a factor of 0
- `to` (`number`) End of the interval corresponding to a factor of 1
- `value` (`number`) Value whose position to calculate

RET
- `number` -- `(value - from) / (to - from)`. Not clamped

ERRORS

Returns `0` if `from == to`.

#### `mt.lerp_angle(from, to, t)`

Interpolates angles in degrees along the **shortest direction**. Use it to avoid taking the long way around, as with `mt.lerp(350, 10, t)` (interpolates 350 degrees -> 10 degrees along the +20 degree direction).

ARGS
- `from` (`number` degree) Starting angle
- `to` (`number` degree) Target angle
- `t` (`number`) Interpolation factor. Not clamped

RET
- `number` degree -- Interpolated angle

#### `mt.smoothstep(edge0, edge1, value)`

Returns a value that transitions smoothly from 0 to 1 as `value` crosses from `edge0` to `edge1` (Hermite interpolation, with zero velocity at both ends).

ARGS
- `edge0` (`number`) Start of the transition, where the result is 0
- `edge1` (`number`) End of the transition, where the result is 1
- `value` (`number`) Value to evaluate

RET
- `number` 0-1 -- Smooth transition value. Clamped outside the interval

ERRORS

- `edge0 == edge1` : Does not throw; divides by zero (`NaN` when `value == edge0`, otherwise `0` or `1`). Ensure `edge0 ~= edge1` in caller code

#### `mt.keyframes(keys, time)`

Evaluates keyframes spanning multiple intervals. Because it can be called directly with `ctx.time`, you can write multistage choreography such as falling -> bouncing -> stopping without manually combining `clamp` and `inverse_lerp`.

ARGS
- `keys` (`table[]`) Array of keyframes. Each element has the form `{ t = <time>, v = <value>, ease = <optional> }`, ordered by ascending `t`
- `time` (`number` seconds) Time to evaluate

Each key's `v` must be either a number or a color table of the form `{ r, g, b, a }` (color keys interpolate in linear RGBA, like `mt.color.lerp`); the two types cannot be mixed within one `keys` array. `ease` is optional (linear by default) and is applied to the interval **leading up to that key**. You can pass an easing name string such as `"out_bounce"`, or any easing function in the form `function(t) ... end`. An empty `keys` array or an unknown easing string raises an error.

If `time` is before the first key, the first value is returned; if it is after the last key, the last value is returned (clamping).

The simulator checks all named easings at any time and reports invalid names with their `keys[index].ease` location. It calls easing functions only when needed for interpolation.

RET
- `number | color` Same as the key values -- Value interpolated within the interval

```lua
-- Fall with a bounce from 0.0 to 0.3 seconds, hold from 0.3 to 0.8 seconds,
-- then exit from 0.8 to 1.3 seconds
local y = mt.keyframes({
    { t = 0.0, v = 1.2 },
    { t = 0.3, v = 0.5, ease = "out_bounce" },
    { t = 0.8, v = 0.5 },
    { t = 1.3, v = -0.2, ease = "in_cubic" },
}, ctx.time)

-- Colors can also be interpolated directly (linear RGBA)
local tint = mt.keyframes({
    { t = 0.0, v = { r = 1.0, g = 1.0, b = 1.0, a = 1.0 } },
    { t = 1.0, v = { r = 1.0, g = 0.4, b = 0.1, a = 1.0 } },
}, ctx.time)
character.fill.use = true
character.fill.color = tint
```

### 3. Progress Distribution

#### `mt.distribute(index, count)`

Distributes a 1-based index evenly across 0-1. The first index maps to `0`, and the last maps to `1`.

ARGS
- `index` (`integer`) 1-based index, such as an index for `ctx.chars[index]`
- `count` (`integer`) Total count, such as `ctx.char_count`

RET
- `number` 0-1 -- `(index - 1) / (count - 1)` constrained to 0-1. Returns `0` if `count <= 1`

```lua
-- Arrange hues in a rainbow according to character position
local hue = mt.distribute(index, ctx.char_count)
character.fill.use = true
character.fill.color = mt.color.from_okhsv(hue, 0.8, 1.0)
```

#### `mt.order_text(entries)`

Converts encoded character or global-part indices into validated `ctx.output.manual_order_text`. Input order and duplicates are preserved.

Use a plain 1-based index or `mt.CHAR | index` for a character, and `mt.PART | index` for a global part. Each index must be an integer from 1 through 1024. `mt.NOT` is rejected because manual order has no exclusion syntax.

ARGS
- `entries` (`integer[]`) Encoded character and global-part indices in output order

RET
- `string` -- Valid manual-order text representing the input sequence; an empty array returns an empty string

```lua
local order = {}
for index = ctx.char_count, 1, -1 do
    order[#order + 1] = mt.CHAR | index
end
ctx.output.manual_order_enabled = true
ctx.output.manual_order_text = mt.order_text(order)
```

#### `mt.CHAR`

Value: `0x0000`. Character-kind flag; combine it with a 1-based character index. Because the value is zero, a plain index is equivalent.

#### `mt.PART`

Value: `0x10000`. Global-part-kind flag; combine it with a 1-based global part index. The low 16 bits are reserved for the index.

#### `mt.NOT`

Value: `0x20000`. Exclusion flag reserved for target syntax. Do not pass it to `mt.order_text`.

#### `mt.each_char(ctx, options?)`

Returns an iterator over shaped characters with optional filtering. `index` always addresses `ctx.chars`, so it can be passed straight to `ctx.chars[index]` or to the `mt.layout.*` helpers. The counter within the filtered subset is `info.n`.

With `order = "random"`, pass `ctx.meta.instance_seed` as `options.seed`, so that the order differs from node to node instead of repeating.

ARGS
- `ctx` (`table`) OnLayout / OnPath context
- `options.from` (`integer` default `1`) First character index to visit
- `options.to` (`integer` default `ctx.char_count`) Last character index to visit, inclusive
- `options.line` (`integer` optional, No filter) Keep only characters with this `line_index`
- `options.order` (`string` default `"asc"`) How `info.progress` is assigned: `"asc"` / `"desc"` / `"center"` / `"random"`
- `options.seed` (`integer` default `0`) Seed selecting the order when `order = "random"`

RET
- `function` -- Iterator yielding `index` (into `ctx.chars`), `character` and `info`

Fields of `info`:

- `progress` : `number` : Normalized position in 0-1 following `order`
- `n` : `integer` : 1-based counter within the filtered subset
- `count` : `integer` : Number of elements in the filtered subset (at least `1`)
- `first` / `last` : `boolean` : Whether this is the first or last element of the filtered subset

`order` only remaps `progress`; the visit order is always ascending by index. Example `progress` sequences for 5 elements:

- `"asc"` : `0, 0.25, 0.5, 0.75, 1`
- `"desc"` : `1, 0.75, 0.5, 0.25, 0`
- `"center"` : `1, 0.5, 0, 0.5, 1`
- `"random"` : A duplicate-free shuffle determined by the seed

`"center"` is the normalized distance from the midpoint. With an even count no element sits on the midpoint, so the minimum is not `0`.

> **Note**: `info` is the same table on every iteration. Copy the values out if they need to outlive the loop.

```lua
-- Open the first line from the center outwards
for index, character, info in mt.each_char(ctx, { line = 1, order = "center" }) do
    local delay = info.progress * 0.4
    character.opacity = character.opacity * mt.saturate((ctx.time - delay) * 4.0)
end
```

#### `mt.each_part(ctx, options?)`

Returns an iterator over shaped parts with optional filtering. It follows the same rules as `mt.each_char`, and additionally resolves the owning character on `info` and can filter by it.

With `order = "random"`, pass `ctx.meta.instance_seed` as `options.seed`, so that the order differs from node to node instead of repeating.

ARGS
- `ctx` (`table`) OnLayout / OnPath context
- `options.from` (`integer` default `1`) First part index to visit
- `options.to` (`integer` default `ctx.part_count`) Last part index to visit, inclusive
- `options.from_char` (`integer` optional, No filter) Keep only parts whose owning character index is at or above this
- `options.to_char` (`integer` optional, No filter) Keep only parts whose owning character index is at or below this
- `options.line` (`integer` optional, No filter) Keep only parts with this `line_index`
- `options.order` (`string` default `"asc"`) How `info.progress` is assigned, as in `mt.each_char`
- `options.seed` (`integer` default `0`) Seed selecting the order when `order = "random"`

`from` / `to` (a range of part indices) and `from_char` / `to_char` (a range of owning character indices) are separate axes. When both are given, only parts satisfying both pass.

RET
- `function` -- Iterator yielding `index` (into `ctx.parts`), `part` and `info`

`info` carries every field from `mt.each_char` plus:

- `char` : `MtCharacter` : The character owning this part (an element of `ctx.chars`)
- `char_index` : `integer` : Index of the owning character in `ctx.chars`
- `index_in_char` : `integer` : Position within the owning character

`info.progress` spans the **whole filtered set** across 0-1. It does not restart on character boundaries. To span 0-1 per character, nest `mt.each_char` and `mt.each_part`.

```lua
-- Lift the parts of characters 3 through 5 in one continuous run
for index, part, info in mt.each_part(ctx, { from_char = 3, to_char = 5 }) do
    part.offset_y = part.offset_y + info.progress * 0.05
    part.rotation = part.rotation + info.char.rotation * 0.5
end
```

#### `mt.stagger(time, index, delay, duration)`

Returns animation progress with a different start time for each index (domino cascade, typewriter, sequential entrance). This is the standard function for character-by-character animation. The animation for index `i` begins `delay * (i - 1)` seconds later and progresses from 0 to 1 over `duration` seconds.

ARGS
- `time` (`number` seconds) Elapsed time since the animation began
- `index` (`integer`) 1-based index
- `delay` (`number` seconds) Delay before the next index begins
- `duration` (`number` seconds) Animation duration for each index

RET
- `number` 0-1 -- Progress clamped to 0-1

ERRORS

- `duration <= 0` : Specify a value greater than 0

```lua
for index = 1, ctx.char_count do
    local progress = mt.stagger(ctx.time, index, 0.08, 0.4)
    ctx.chars[index].offset_y = ctx.chars[index].offset_y + (1.0 - mt.ease.out_cubic(progress)) * 0.2
end
```

#### `mt.stagger_progress(progress, position, span)`

Adds a position-dependent start delay to an existing 0-1 normalized progress for synchronized group cascade within a shared window.
The element at `position = 0` starts with the shared progress, while the element
at `position = 1` starts when the shared progress reaches `span`. Every element
finishes when the shared progress reaches 1.

Use `mt.stagger` when constructing progress from time in seconds, an index, and
an individual animation duration. Use `mt.stagger_progress` when distributing
progress already obtained from a helper such as
`mt.timeline.intro_outro_seconds`.

ARGS
- `progress` (`number` 0-1) Shared progress to distribute. Values outside the range are accepted, and the result is clamped to 0-1
- `position` (`number` 0-1) Normalized element position. Values outside the range are clamped to 0-1. Usually `info.progress`
- `span` (`number` less than 1) Fraction of the shared window across which start times are distributed

RET
- `number` 0-1 -- Progress for the element at `position`

The result is calculated as follows:

```lua
mt.saturate((progress - mt.saturate(position) * span) / (1.0 - span))
```

ERRORS

- `progress` or `position` is not finite : Error
- `span` is not finite : Error
- `span < 0` or `span >= 1` : Error

```lua
local introProgress, outroProgress =
    mt.timeline.intro_outro_seconds(ctx, 0.5, 0.5, 5.0)

for _, character, info in mt.each_char(ctx, { order = "center" }) do
    local appear = mt.ease.out_back(
        mt.stagger_progress(introProgress, info.progress, 0.35))
    local disappear = mt.ease.in_cubic(
        mt.stagger_progress(outroProgress, info.progress, 0.25))

    character.scale = character.scale * appear
    character.opacity = character.opacity * appear * (1.0 - disappear)
end
```

Changing the `order` of `mt.each_char` or `mt.each_part` changes only the start
time assignment, not the loop's visit order.

#### `mt.stagger_pattern(time, index, count, pattern, delay, duration, seed?)`

Returns staggered progress with a configurable starting direction or order (ascending, descending, center-out ripple, duplicate-free random).

With `pattern = "random"`, pass `ctx.meta.instance_seed` as `seed`, so that the pattern differs from node to node instead of repeating.

ARGS
- `time` (`number` seconds) Time to evaluate
- `index` (`integer`) 1-based index
- `count` (`integer`) Total count, such as `ctx.char_count`
- `pattern` (`string`) Progression pattern: `"asc"` / `"desc"` / `"center"` / `"random"`
- `delay` (`number` seconds) Start delay
- `duration` (`number` seconds) Animation duration
- `seed` (`integer` default `42`) Random seed when `pattern = "random"`

`"random"` assigns a duplicate-free shuffled rank to each index. Ranks are always exactly one apart, so the delays stay evenly spaced.

RET
- `number` 0-1 -- Progress clamped to 0-1

ERRORS

- `duration <= 0` : Specify a value greater than 0

### 4. Distance-Based Influence

#### `mt.falloff(distance, radius)`

Returns an influence weight that is strongest at the center and decreases smoothly with distance (wavefront, passing shine, ripple, shockwave, localized emphasis). The return value is 0-1.

ARGS
- `distance` (`number` Input coordinate system) Distance from the center of the effect
- `radius` (`number` Input coordinate system) Spread of the falloff. At this distance, the weight is approximately `0.37` (`e^-1`)

This is a standard choice for **concentrating an effect around a particular position**, such as a wave crest, a moving highlight, or emphasis focused on one location.

Choosing between it and `mt.smoothstep`: `smoothstep` becomes exactly 0 outside its range, creating a cutoff, whereas `falloff` has a tail that continues indefinitely. As a result, a moving crest or light appears to **pass through continuously**. It also avoids the corner produced by linear falloff such as (`1 - d/r`).

RET
- `number` 0-1 -- Distance-based influence weight

```lua
-- Raise only the characters currently being passed by the waveFront
local distance = characterRadius - waveFront
character.offset_y = character.offset_y + mt.falloff(distance, 0.25) * 0.1
```

> [!NOTE]
> Passing `0` for `radius` returns `0` to avoid division by zero.

### 5. Deterministic Random Values and Noise

#### `mt.random(seed, index, channel?)`

A stable random value determined solely by the `(seed, index, channel)` tuple. Because it does not depend on call order, it can safely be used to vary individual characters or parts (`math.random` depends on call order and cannot be used safely for this purpose).

> [!TIP]
> Name each use with `channel`, such as `"angle"` or `"distance"`, to obtain independent
> random values without manually salting the seed or index.

Build `seed` from `ctx.meta.instance_seed`, so that the values differ from node to node instead of repeating.

ARGS
- `seed` (`integer`) Value selecting the random sequence. Use the same seed for the same purpose
- `index` (`integer`) Position within the sequence, such as a character index
- `channel` (`string` optional) Name separating one use from another.

RET
- `number` 0-1 -- Random value in `[0, 1)`. The same arguments always produce the same value

ERRORS

The UTF-8 bytes of `channel` are converted with a fixed 32-bit hash. Unicode normalization
is not performed, so ASCII names such as `"angle"` or `"color.hue"` are recommended.
The 32-bit hash can theoretically collide and is not suitable for cryptographic use.

#### `mt.random_range(seed, index, low, high, channel?)`

Returns the result of `mt.random` mapped to `[low, high)`. An optional string `channel` separates random sequences by purpose.

ARGS
- `seed` / `index` (`integer`) Same as `mt.random`
- `low` / `high` (`number`) Output range
- `channel` (`string` optional) Same as `mt.random`.

RET
- `number` Same as the output range -- Stable random value in `[low, high)`

#### `mt.distributed_random(seed, index, count, low, high, channel?)`

Assigns `count` evenly spaced values in `[low, high)` to 1-based indices through a deterministic permutation. Unlike independent calls to `mt.random_range`, the complete set has no clusters or duplicate values. Use `info.n` and `info.count` with `mt.each_char` or `mt.each_part` so filtered indices remain contiguous.

ARGS
- `seed` (`integer`) Value selecting the permutation and common offset
- `index` (`integer`) Assignment position from 1 through `count`
- `count` (`integer`) Number of values; must be at least 1
- `low` / `high` (`number`) Finite output bounds with `low < high`
- `channel` (`string` optional) Name separating independent assignments

RET
- `number` Same as the output range -- Stable assigned value in `[low, high)`; adjacent sorted values differ by `(high - low) / count`

```lua
for _, character, info in mt.each_char(ctx) do
    local phase = mt.distributed_random(
        ctx.meta.instance_seed, info.n, info.count, 0.0, math.pi * 2.0, "phase")
    character.offset_y = character.offset_y + mt.wave(ctx.time, 0.5, phase) * 0.03
end
```

#### `mt.noise1(x, seed?)`

Deterministic one-dimensional value noise. Returns a fluctuation that varies smoothly and continuously with `x`. Passing time as `x` produces temporal fluctuation; passing a position produces spatial fluctuation.

ARGS
- `x` (`number`) Sample position. Values are smoothly interpolated between lattice points at integer intervals
- `seed` (`integer` default `0`) Value that changes the fluctuation pattern

RET
- `number` -1-1 -- Continuous value that is always the same for the same arguments

```lua
-- Handheld-camera-style shake with a different phase for each character
character.rotation = character.rotation + mt.noise1(ctx.time * 0.8, index) * 4.0
```

#### `mt.noise2(x, y, seed?)`

Deterministic two-dimensional value noise. Returns smooth fluctuation at position `(x, y)`. Passing time on one axis and character position on the other can create fluctuation that "flows through space."

ARGS
- `x` / `y` (`number`) Sample position
- `seed` (`integer` default `0`) Value that changes the fluctuation pattern

RET
- `number` -1-1 -- Continuous value that is always the same for the same arguments

#### `mt.wiggle(time, frequency, amplitude, octaves?, seed?)`

Computes deterministic organic tremor (camera shake, wandering float, handheld jitter).

ARGS
- `time` (`number` seconds) Time to evaluate
- `frequency` (`number` Hz) Number of fluctuations per second
- `amplitude` (`number` Same as the output value) Amplitude of the first octave. This is not the maximum sum across multiple octaves
- `octaves` (`integer` default `1`) Number of noise octaves to layer
- `seed` (`integer` default `0`) Random seed

RET
- `number` Same as `amplitude` -- Fluctuation value

When `octaves > 1`, the amplitudes are halved as they are added, so the theoretical absolute upper bound is `amplitude * (2 - 2^(1 - octaves))`, approaching `2 * amplitude` as the number of octaves increases.

### 6. Cycles and Springs

#### `mt.cycle(t, period)`

Repeating 0 to 1 linear sawtooth ramp (looping animation, continuous timer, beacon sweep).

ARGS
- `t` (`number` seconds) Time to evaluate
- `period` (`number` seconds) Length of one cycle

RET
- `number` 0-1 -- Progress greater than or equal to 0 and less than 1

ERRORS

- `period <= 0` : Specify a value greater than 0

#### `mt.pingpong(t, period)`

Repeating 0 to 1 to 0 back-and-forth motion (pendulum, shuttle loop).

ARGS
- `t` (`number` seconds) Time to evaluate
- `period` (`number` seconds) Length of one round trip

RET
- `number` 0-1 -- Oscillating value from 0 to 1

ERRORS

- `period <= 0` : Specify a value greater than 0

#### `mt.wave(t, frequency, phase?)`

Computes a sine wave harmonic oscillation (floating, bobbing, undulating, breathing). Shorthand for `sin(2 * pi * frequency * t + phase)`.

ARGS
- `t` (`number` seconds) Time to evaluate
- `frequency` (`number` Hz) Number of cycles per second
- `phase` (`number` radian default `0`) Phase offset. It can also offset the wave for each index

RET
- `number` -1-1 -- Waveform value

#### `mt.wave_square(t, frequency, phase?)`

Computes a square wave periodic toggle between -1 and 1 (blink, strobe, flashing).

ARGS
- `t` (`number` seconds) Time to evaluate
- `frequency` (`number` Hz) Number of cycles per second
- `phase` (`number` radian default `0`) Phase offset

RET
- `number` -- `-1.0` or `1.0`

#### `mt.wave_triangle(t, frequency, phase?)`

A triangle wave.

ARGS
- `t` (`number` seconds) Time to evaluate
- `frequency` (`number` Hz) Number of cycles per second
- `phase` (`number` radian default `0`) Phase offset

RET
- `number` -1-1 -- Value that travels linearly back and forth between `-1.0` and `1.0`

#### `mt.wave_sawtooth(t, frequency, phase?)`

A sawtooth wave.

ARGS
- `t` (`number` seconds) Time to evaluate
- `frequency` (`number` Hz) Number of cycles per second
- `phase` (`number` radian default `0`) Phase offset

RET
- `number` -1-1 -- Repeating value that rises linearly from `-1.0` to less than `1.0`

#### `mt.spring(t, frequency, damping)`

Computes a damped harmonic oscillation (elastic recoil, jiggle, wobble, overshoot settling). It begins at `1` when `t = 0` and converges toward `0` while oscillating.

ARGS
- `t` (`number` seconds) Elapsed time since the motion began. Returns the initial value when `t <= 0`
- `frequency` (`number` Hz) Number of oscillations per second
- `damping` (`number` 1/second) Damping strength. Larger values converge faster

RET
- `number` -- Damped oscillation value converging from the initial value 1 toward 0

For `t > 0`, it calculates `exp(-damping * t) * cos(2 * pi * frequency * t)`.

> [!WARNING]
> **The return value is not confined to 0-1.** During damping, it can take **negative values** (for `damping >= 0`, `|result| <= 1`). This is the overshoot effect itself, analogous to `mt.ease.out_back` / `elastic` extending outside 0-1.
>
> - **Suitable uses**: A **residual displacement** such as `offset`, `rotation`, or scatter amount (for example, `character.offset_y + settle * 0.1`)
> - **Unsuitable uses**: Direct assignment to progress, `opacity`, `scale`, or `stretch`, or use as the `t` argument to `mt.lerp`. If you need progress, use `mt.ease.*` or `mt.saturate`, and do not multiply a scale factor directly by a negative value (`scale` and `stretch` have no host-side positive lower bound and can reach rendering while still negative, and `opacity` is clamped to 0-1 immediately before rendering)

```lua
-- Use as deviation from the target position (maximum at t=0 and converges over time; negative intervals are overshoot)
local settle = mt.spring(ctx.time - start_time, 3.0, 4.0)
character.offset_y = character.offset_y + settle * 0.1
```

### 7. Displacement from Polar Coordinates

#### `mt.polar_offset_2d(angleDegrees, radius)`

Converts a polar direction (degrees) and radius into a Y-up canvas offset pair (radial scatter, orbital motion, circular explosion). It lets you express motion such as scattering, gathering, and orbiting without writing `cos` / `sin`.

ARGS
- `angleDegrees` (`number` degree) Direction. As with coordinates, 0 degrees points right and positive values rotate clockwise
- `radius` (`number` canvas normalized displacement) Distance in that direction

RET (multiple values)
1. `number` canvas normalized displacement -- `offsetX`
2. `number` canvas normalized displacement -- `offsetY`

The input angle uses the same screen-based convention as `rotation` / `shadow.angle` (90 degrees points down), but the returned values are Y-up. They can be added directly to `offset_x` / `offset_y`. `mt.projectile_2d` uses the same convention.

```lua
-- Scatter characters radially
local angle = mt.distribute(index, ctx.char_count) * 360.0
local dx, dy = mt.polar_offset_2d(angle, 0.3 * scatterAmount)
character.offset_x = character.offset_x + dx
character.offset_y = character.offset_y + dy
```

#### `mt.direction_to_rotation_2d(dx, dy, aspectRatio?)`

Returns the clockwise-positive rotation angle in degrees for a Y-up vector. `dx` and `dy` are required numbers; with the third argument omitted, both axes use the same scale (for example, both in pixels). Right is 0, down is 90, up is -90. The result is in [-180, 180]; a zero vector returns 0. This is the inverse direction conversion of `mt.polar_offset_2d` for a positive radius.

The optional `aspectRatio` argument scales X and defaults to 1. For deltas measured as canvas width/height ratios, pass `ctx.canvas.aspect_ratio` as the third argument. The function does not transform between local and global spaces. Use the same coordinate space as the target rotation. The returned heading assumes the object's unrotated forward direction is +X; add an orientation offset for artwork facing another direction.

```lua
local dx, dy = mt.polar_offset_2d(45, 0.1)
character.rotation = character.rotation + mt.direction_to_rotation_2d(dx, dy) -- turns the character by 45 degrees

-- Heading from normalized canvas deltas, with equally scaled axes:
local heading = mt.direction_to_rotation_2d(deltaX, deltaY, ctx.canvas.aspect_ratio)
```

### 8. Physical Motion

#### `mt.bounce_y(config)` / `mt.bounce_x(config)`

Calculates and returns the position, velocity, Squash & Stretch, and contact-position correction for a one-dimensional ballistic bounce against a floor (Y axis) or wall (X axis). It does not modify characters or parts directly. Both a configuration-table form and a positional-argument form are supported.

ARGS
- `config` (`table`) Settings for time, collision surface, starting position, gravity or acceleration, restitution, initial velocity, and Squash & Stretch

##### Shared `config`

- `t` (`number` seconds default `0.0`) Elapsed time since the animation began
- `restitution` (`number` default `0.5`) Coefficient of restitution. Larger values produce a stronger rebound after impact
- `start_velocity` (`number` canvas normalized displacement/second default `0.0`) Initial velocity along the axis
- `squash` (`number` factor default `0.15`) Strength with which the contact axis is compressed according to impact velocity
- `stretch` (`number` factor default `0.02`) Strength with which the direction-of-motion axis is extended according to movement velocity
- `flexibility` (`number` radian/second default `16.0`) Oscillation speed when returning to the original shape after impact
- `damping` (`number` 1/second default `7.0`) Rate at which post-impact oscillation settles

##### `config` Specific to `mt.bounce_y`

- `ground_y` (`number` canvas normalized position default `0.0`) Y coordinate of the floor to collide with
- `start_y` (`number` canvas normalized position default `0.0`) Starting Y coordinate
- `gravity` (`number` canvas normalized displacement/second^2 default `9.81`) Magnitude of acceleration toward the floor

##### `config` Specific to `mt.bounce_x`

- `wall_x` (`number` canvas normalized position default `0.0`) X coordinate of the wall to collide with
- `start_x` (`number` canvas normalized position default `0.0`) Starting X coordinate
- `acceleration` (`number` canvas normalized displacement/second^2 default `9.81`) Magnitude of acceleration toward the wall

##### Positional-Argument Form

Instead of a configuration table, you can pass each value in the following order.

```lua
mt.bounce_y(t, groundY, startY, gravity, restitution, startVelocity,
    squashStrength, stretchStrength, flexibility, damping)

mt.bounce_x(t, wallX, startX, acceleration, restitution, startVelocity,
    squashStrength, stretchStrength, flexibility, damping)
```

Each argument can be omitted and uses the same default as the corresponding `config` field.

RET (one of)
- `table` -- In configuration-table form, a table containing position, velocity, deformation, and collision state
- 8 values (`number` / `nil`) As appropriate for each value -- In positional-argument form, returns `pos, stretch_x, stretch_y, offset_correction, velocity, last_impact_time, next_impact_time, impact_count` (`last_impact_time` and `next_impact_time` can be `nil`)

##### Return-Value Table

- `pos` : `number` : canvas normalized position : Calculated coordinate along the axis
- `y` : `number` : canvas normalized position : Calculated Y coordinate for `mt.bounce_y`. Same value as `pos`
- `x` : `number` : canvas normalized position : Calculated X coordinate for `mt.bounce_x`. Same value as `pos`
- `velocity` : `number` : canvas normalized displacement/second : Velocity along the axis at that time
- `stretch_x` / `stretch_y` : `number` : multiplier : X- and Y-axis stretch factors incorporating Squash & Stretch
- `offset_y` : `number` : Ratio of `bounds_height` : Correction used by `mt.bounce_y` to preserve the contact position
- `offset_x` : `number` : Ratio of `bounds_width` : Correction used by `mt.bounce_x` to preserve the contact position
- `last_impact_time` : `number` / `nil` : seconds : Time of the previous impact. `nil` if no impact has occurred yet
- `next_impact_time` : `number` / `nil` : seconds : Time of the next impact. `nil` if the object has already settled
- `impact_count` : `integer` : impacts : Number of impacts so far
- `settled` : `boolean` : Whether the bounce has ended and the object has settled

The table's `[1]` through `[5]` entries also provide, in order, the axis coordinate, `stretch_x`, `stretch_y`, contact-position correction, and `velocity`.

In positional-argument form, the function returns the axis coordinate, `stretch_x`, `stretch_y`, contact-position correction, `velocity`, `last_impact_time`, `next_impact_time`, and `impact_count`, in that order. `settled` is available only in configuration-table form.

##### Notes

- Normally, specify a `restitution` value greater than or equal to `0` and less than `1`.
- The sign of `gravity` or `acceleration` is ignored; its absolute value is treated as the acceleration magnitude (must be non-zero).

```lua
-- Precisely calculate Y-axis bounce physics with a detailed configuration table
local b = mt.bounce_y({
    t = ctx.time,
    ground_y = 0.1,
    start_y = 0.6,
    gravity = 9.81,
    restitution = 0.5,
    squash = 0.2,
    stretch = 0.03,
    flexibility = 18.0,
    damping = 6.0,
})

-- Apply the calculation results flexibly
local character = ctx.chars[1]
local curX = mt.layout.get_canvas_position_2d(ctx, character)
local targetY = b.y + b.offset_y * character.geometry.bounds_height
mt.layout.place_2d(ctx, character, curX, targetY)
character.stretch_x = character.stretch_x * b.stretch_x
character.stretch_y = character.stretch_y * b.stretch_y
```

#### `mt.bounce_ground(ctx, item, groundY, config?)`

A simple convenience function that drops a character or part `item` toward a ground line at height `groundY` (for example, `0.1`), then makes it bounce and land with a springy motion. It moves the item with `offset_y` (and `offset_x` with `ground_mode = "absolute"`), and multiplies `stretch_x` and `stretch_y` by the squash and stretch of the bounce.

The squash and stretch multiply the stretch the item already has, so the Inspector's Stretch and a stretch written before the call are kept, and a settled item has the shape it had before the call. The lower edge of the box, the side that meets the ground, stays where the trajectory puts it while the item squashes. The box is measured as drawn, with the item's own scale, stretch, and rotation, so a settled item stands on the ground whatever its size.

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Character or part to modify
- `groundY` (`number` canvas normalized coordinate) Y coordinate at which to land
- `config` (`table` default `nil`) Settings such as starting position, contact reference, and physical parameters

RET
- `table` -- Calculated bounce state

##### Changes

- `item.offset_y` : `number` : canvas normalized displacement : Moves the item along the bounce
- `item.offset_x` : `number` : canvas normalized displacement : When `ground_mode = "absolute"`, sets the displacement that preserves the current X position on the canvas. With `"relative"` it is not changed
- `item.stretch_x` / `item.stretch_y` : `number` : multiplier : Multiplied by the Squash & Stretch from the bounce state

##### `config`

- `t` (`number` seconds default `ctx.time`) Time to evaluate
- `delay` (`number` seconds default `0.0`) Waiting time before motion begins
- `start_mode` (`string` default `"absolute"` when `start_y` is specified; otherwise `"relative"`) Reference for the starting position. `"relative"` lifts the item `drop_height` above where it is; `"absolute"` starts the `align_to` point at `start_y`
- `start_y` (`number` canvas normalized position default `nil`) Starting height of the `align_to` point used when `start_mode = "absolute"`, measured in the coordinates of the ground (`ground_mode`): with `ground_mode = "relative"` it is a height in the item's parent
- `drop_height` (`number` canvas normalized displacement default `0.3`) How much higher than where it is the item starts to fall when `start_mode = "relative"`. The height is seen from the ground and measured in its coordinates (`ground_mode`), so a turned parent does not turn it away from the ground
- `ground_mode` (`string` optional, Same as `start_mode`) Where the ground is. `"absolute"`: a horizontal line on the canvas at height `groundY`, which moving, turning, or scaling the parent does not move. `"relative"`: a line at height `groundY` in the item's parent (the Global for a character; the character and the Global for a part), which the parent's position, rotation, scale, and stretch move and turn as they move the item. With the parent at rest, both are the same line
- `align_to` (`string` default `"bottom"`) Position to place on the ground. `"bottom"` / `"bounds_bottom"` means the bottom edge of the ink bounds, `"baseline"` means the character's horizontal baseline, and `"center"` means the center of the ink bounds. For a part, which has no baseline, `"baseline"` falls back to the bottom edge. The Simulator reports any other value at the call site
- `gravity` (`number` canvas normalized displacement/second^2 default `4.0`) Magnitude of acceleration toward the ground
- `restitution` (`number` default `0.45`) Coefficient of restitution
- `start_velocity` (`number` canvas normalized displacement/second default `0.0`) Initial velocity along the Y axis
- `squash` (`number` factor default `0.15`) Strength with which the contact axis is compressed according to impact velocity
- `stretch` (`number` factor default `0.02`) Strength with which the direction-of-motion axis is extended according to movement velocity
- `flexibility` (`number` radian/second default `16.0`) Oscillation speed when returning to the original shape after impact
- `damping` (`number` 1/second default `7.0`) Rate at which post-impact oscillation settles

The edges are those of the ink bounds as drawn in the coordinates of the ground: with `ground_mode = "absolute"`, the canvas-space rectangle after every rotation and scale; with `"relative"`, the rectangle after the item's own rotation, scale, and stretch, in its parent.

A second call for the same item in the same frame multiplies the squash again. Set the item's scale and stretch before calling, and call it once per item per frame. The Simulator reports a setting the function does not take, such as a misspelled `align_to`, at the call site.

```lua
-- Drop every character vertically from a common fixed screen height (0.85) and land on the BB edge
mt.bounce_ground(ctx, ctx.chars[i], 0.1, { start_mode = "absolute", start_y = 0.85, align_to = "bottom" })

-- Drop from a position a fixed distance (0.3) above each character and align to the baseline
mt.bounce_ground(ctx, ctx.chars[i], 0.1, { start_mode = "relative", drop_height = 0.3, align_to = "baseline" })

-- Even with global.rotation applied, drop from screen position 0.85 and land precisely at screen position 0.1
mt.bounce_ground(ctx, ctx.chars[i], 0.1, {
    start_mode = "absolute", start_y = 0.85,
    ground_mode = "absolute", align_to = "bottom"
})
```

> [!NOTE]
> When `"absolute"` is specified, **both** `offset_x` and `offset_y` are written to place the item at the specified Canvas position (rotation couples the two axes, so changing only one cannot reach the target coordinate). The offset on the non-bounce axis acts as a correction that preserves the current screen position. Under a collapsed parent (`scale * stretch` of 0 or a tiny value), the item goes to the reachable point nearest the target, as with `mt.layout.place_2d`. With `"relative"`, the item falls along its parent's vertical, so only `offset_y` changes.

#### `mt.bounce_wall(ctx, item, wallX, config?)`

A simple convenience function that makes a character or part `item` collide with and bounce off a wall line at horizontal position `wallX` (for example, `0.9`). It moves the item with `offset_x` (and `offset_y` with `wall_mode = "absolute"`), and multiplies `stretch_x` and `stretch_y` by the squash and stretch of the bounce.

Same squash/stretch preservation, once-per-frame, and unknown-key rules as `mt.bounce_ground`, applied horizontally against `wallX`.

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Character or part to modify
- `wallX` (`number` canvas normalized coordinate) X coordinate of the collision target
- `config` (`table` default `nil`) Settings such as starting position, collision reference, and physical parameters

RET
- `table` -- Calculated bounce state

##### Changes

- `item.offset_x` : `number` : canvas normalized displacement : Moves the item along the bounce
- `item.offset_y` : `number` : canvas normalized displacement : When `config.wall_mode = "absolute"`, sets the displacement that preserves the current Y position on the canvas. With `"relative"` it is not changed
- `item.stretch_x` / `item.stretch_y` : `number` : multiplier : Multiplied by the Squash & Stretch at impact

##### `config`

- `t` (`number` seconds default `ctx.time`) Time to evaluate
- `delay` (`number` seconds default `0.0`) Waiting time before motion begins
- `start_mode` (`string` default `"absolute"` when `start_x` is specified; otherwise `"relative"`) Reference for the starting position. `"relative"` pulls the item `travel_distance` back from where it is, away from the wall; `"absolute"` starts the `align_to` point at `start_x`
- `start_x` (`number` canvas normalized position default `nil`) Starting position of the `align_to` point used when `start_mode = "absolute"`, measured in the coordinates of the wall (`wall_mode`): with `wall_mode = "relative"` it is a position in the item's parent
- `travel_distance` (`number` canvas normalized displacement default `0.3`) How much farther from the wall than where it is the item starts to move when `start_mode = "relative"`. The distance is seen from the wall and measured in its coordinates (`wall_mode`), so a turned parent does not turn it away from the wall
- `wall_mode` (`string` optional, Same as `start_mode`) Where the wall is. `"absolute"`: a vertical line on the canvas at `wallX`, which moving, turning, or scaling the parent does not move. `"relative"`: a line at `wallX` in the item's parent (the Global for a character; the character and the Global for a part), which the parent's position, rotation, scale, and stretch move and turn as they move the item. With the parent at rest, both are the same line
- `align_to` (`string` optional, Determined from the direction of travel) Position to make contact. Defaults to `"right"` when approaching from the left and `"left"` when approaching from the right. `"bounds_right"`, `"bounds_left"`, and `"center"` can also be specified. The Simulator reports any other value at the call site
- `accel` / `acceleration` (`number` canvas normalized displacement/second^2 default `4.0`) Magnitude of acceleration toward the wall. `accel` takes precedence
- `restitution` (`number` default `0.45`) Coefficient of restitution
- `start_velocity` (`number` canvas normalized displacement/second default `0.0`) Initial velocity along the X axis
- `squash` (`number` factor default `0.15`) Strength with which the contact axis is compressed according to impact velocity
- `stretch` (`number` factor default `0.02`) Strength with which the direction-of-motion axis is extended according to movement velocity
- `flexibility` (`number` radian/second default `16.0`) Oscillation speed when returning to the original shape after impact
- `damping` (`number` 1/second default `7.0`) Rate at which post-impact oscillation settles

```lua
-- Launch every part from a common fixed screen position (0.1) and bounce it off the wall (wallX = 0.9)
mt.bounce_wall(ctx, ctx.parts[i], 0.9, { start_mode = "absolute", start_x = 0.1, delay = i * 0.05 })

-- Launch from a position a fixed distance (0.25) behind each part
mt.bounce_wall(ctx, ctx.parts[i], 0.9, { start_mode = "relative", travel_distance = 0.25 })
```

#### `mt.impact_squash(config)`

Calculates a **Squash & Stretch impulse that compresses and rebounds at the instant of impact**. It uses the damped oscillation `sin(omega * t) * exp(-gamma * t)`, compressing most strongly immediately after impact and returning to the original shape while oscillating.

Because `mt.bounce_*` already applies Squash & Stretch internally, use this function when you want to represent an impact **at timing you control yourself**, such as colliding with another character or hitting something other than the ground.

ARGS
- `config` (`table`) Settings for impact time and deformation characteristics

##### `config`

- `t` (`number` seconds default `0.0`) Current time. Before `impact_time`, returns values with no deformation
- `impact_time` (`number` seconds default `0.0`) Time of impact. You can pass `last_impact_time` from `mt.bounce_*`
- `squash` (`number` ratio default `0.15`) Maximum compression amount. With `0.2`, the height is 80% at maximum compression
- `stiffness` (`number` radian/second default `25.0`) Speed of return to the original shape
- `damping` (`number` 1/second default `12.0`) Rate at which oscillation settles

RET (multiple values)
1. `number` multiplier -- `stretchX`. X-axis stretch factor
2. `number` multiplier -- `stretchY`. Y-axis stretch factor. It is the reciprocal of `stretchX` to preserve volume
3. `number` Ratio of `bounds_height` -- `offsetCorrection`. Corrects the contact-position shift caused by compression. Multiply it by `bounds_height` and add it to `offset_y`

The name and meaning of `squash` are shared with the `squash` setting of `mt.bounce_*`.

```lua
-- Choose the impact time yourself and apply compression
local sx, sy, correction = mt.impact_squash({
    t = ctx.time,
    impact_time = landTime,
    squash = 0.2,
})
character.stretch_x = character.stretch_x * sx
character.stretch_y = character.stretch_y * sy
character.offset_y = character.offset_y + correction * character.geometry.bounds_height
```

#### `mt.projectile_2d(config)` / `mt.projectile_2d(t, speed?, angle?, gravity?, spin?, drag?)`

Closed-form 2D ballistic flight from launch velocity under gravity (cannon launch, falling debris, ballistic trajectory). While `mt.bounce_y` / `mt.bounce_x` model motion that strikes a surface and bounces, this function is for motion that is thrown and does not land (scattered debris, explosions, and tosses).

ARGS
- `config` (`table`) Settings such as elapsed time since launch, initial velocity, direction, and gravity

##### `config`

- `t` (`number` seconds default `0.0`) Elapsed time since launch. Negative values are treated as `0`
- `speed` (`number` canvas normalized displacement/second default `0.0`) Initial speed
- `angle` (`number` degrees default `0.0`) Launch direction. `0` points right, and the positive direction is clockwise. `-90` points straight up
- `gravity` (`number` canvas normalized displacement/second^2 default `4.0`) Downward acceleration
- `spin` (`number` degrees/second default `0.0`) Angular velocity. The returned `rotation` can be assigned directly to the field of the same name
- `drag` (`number` 1/second default `0.0`) Exponential decay rate for air resistance. `0` means no decay
- `start_x` / `start_y` (`number` canvas normalized position default `0.0`) Launch position. If omitted, returns displacement relative to the origin

Positional form `mt.projectile_2d(t, speed?, angle?, gravity?, spin?, drag?)` takes the first 6 `config` fields with the same defaults (`speed` through `drag` optional) and returns 5 numbers `x, y, rotation, velocity_x, velocity_y` relative to the origin.

RET (one of)
- `table` -- In table form, returns a result containing `x`, `y`, `rotation`, `velocity_x`, and `velocity_y`. The same values are also available as `[1]` through `[5]`
- Multiple `number` values As appropriate for each value -- In positional-argument form, returns `x`, `y`, `rotation`, `velocity_x`, and `velocity_y`, in that order

> [!IMPORTANT]
> **The angle is screen-based (clockwise), but the returned `y` uses Canvas coordinates (positive upward).**
> With `angle = -90` (launched straight up), `y` increases and then begins decreasing under gravity. It can be added directly to `offset_y`.

```lua
-- Scatter fragments in a fan and make them fall while rotating
local angle = mt.random_range(seed, index, -140.0, -40.0, "angle")
local speed = mt.random_range(seed, index, 0.6, 1.2, "speed")
local flight = mt.projectile_2d({
    t = ctx.time - burstTime,
    speed = speed,
    angle = angle,
    gravity = 3.0,
    spin = mt.random_range(seed, index, -360.0, 360.0, "spin"),
})
part.offset_x = part.offset_x + flight.x
part.offset_y = part.offset_y + flight.y
part.rotation = part.rotation + flight.rotation
```

#### `mt.friction_decay(t, speed, friction)`

Calculates exponential friction deceleration from initial velocity (sliding stop, braking inertia). It lets you control motion that "rushes in and glides to a stop" using the physical quantities initial velocity and coefficient of friction, rather than arrival time.

ARGS
- `t` (`number` seconds) Elapsed time. Negative values are treated as `0`
- `speed` (`number` canvas normalized displacement/second) Initial speed
- `friction` (`number` 1/second) Decay rate (`0.0` for uniform linear motion). Larger values stop sooner

RET (multiple values)
1. `number` canvas normalized displacement -- `distance`. Distance traveled so far
2. `number` canvas normalized displacement/second -- `currentSpeed`. Speed at that time

The final travel distance converges to `speed / friction`. Conversely, if the stopping distance is known, you can set `speed = distance * friction`.

Choosing between it and `mt.ease.out_expo`: easing represents progress from 0 -> 1 over a fixed duration, whereas this function treats initial velocity and friction as independent physical quantities. This allows adjustments such as **changing only the initial velocity while preserving the character of the deceleration**.

```lua
-- Slide in from the left and stop through friction
local travelled = mt.friction_decay(ctx.time - startTime, 2.0, 4.0)
character.offset_x = character.offset_x - 0.5 + travelled
```

> [!NOTE]
> When `friction` is extremely small (`1e-4` or less), motion is treated as uniform linear motion. This avoids numerical cancellation and is effectively equivalent to frictionless motion in practical use.

### 9. Color

A color is a `{ r, g, b, a }` table with each component from `0` to `1`.
RGBA is the color storage format. When calculating colors, select the color space that matches the intent.

#### `mt.color.resolve_fill(ctx, target, options?)`

Resolves the fill applied to a character or part and returns its base color,
fill mode, and object opacity. It is available in `OnLayout` and `OnPath`.
With no `options` it returns the final fill the target is drawn with; `options.level`
stops the inheritance at an earlier tier (see Style inheritance).

ARGS
- `ctx` (`table`) Current OnLayout or OnPath context
- `target` (`character | part`) An element of `ctx.chars` or `ctx.parts`
- `options` (`table` default `nil`) `{ level = "global" | "character" | "part" }`

RET (multiple values)
1. `color` -- `color`: Copy of the resolved solid color, or of the Global gradient's starting color (`ctx.global.gradient.stops[1].v` when `stops` is set, otherwise `ctx.global.fill.color`)
2. `string` -- `mode`: `"solid"` / `"gradient"` / `"transparent"`
3. `number` 0-1 -- `opacity`: Product of `opacity` values across tiers up to `options.level` (default: Global, owning character, and target part), clamped to 0-1

For a part, resolution checks `part.fill.use`, then the owning character's
`fill.use`, then Global. For a character, it checks only the character and
Global; individual colors on descendant parts are not included. When an
individual color is selected, `mode` is always `"solid"`.

When the fill reaches Global, the mode is `"transparent"` if
`fill.transparent` is `true`, `"solid"` if `gradient.color_space` is `"none"`,
and `"gradient"` for every other gradient mode.

The returned `opacity` does not include the color's own `a` component. The
returned color is a new table, so modifying it does not affect the original
`fill.color`.

```lua
for _, part in mt.each_part(ctx) do
    local color, mode, opacity = mt.color.resolve_fill(ctx, part)
    if mode == "gradient" and opacity > 0.0 then
        -- This part is filled by the Global gradient.
        print(color.r, ctx.global.gradient.end_color.r)
    end
end
```

#### Color construction, decomposition, and interpolation

The functions below return new tables and do not modify their arguments. `from_*` constructs a color
from components, `to_*` decomposes a color into a component table, and `lerp*` constructs a color from
two colors and `t`. An omitted `alpha`, or a missing `a` in a color passed to `to_*`, becomes `1.0`.
`hue` uses one full turn as its unit; out-of-range input wraps to `[0, 1)`. No interpolation function
clamps `t`. OKHSV/OKHSL `saturation`, `value`, and `lightness` inputs are constrained to 0-1.
`lerp_oklch` / `lerp_okhsv` / `lerp_okhsl` take the shortest hue path by default and inherit the colored
endpoint's hue when the other endpoint is achromatic. An exact half-turn preserves the sign of the hue difference.
`lerp_oklch(from, to, t, "long")` takes the longer hue path; `"short"` or omission
keeps the shorter path. Equal hues make one increasing revolution with `"long"`, including hues inherited
from a colored endpoint. Other `hueMethod` values are errors.

- `mt.color.lerp(from, to, t)` - Linearly interpolates RGBA components.
- `mt.color.from_hsv(hue, saturation, value, alpha?)` - Constructs a color from normalized HSV.
- `mt.color.with_alpha(color, alpha)` - Preserves RGB and replaces only alpha.
- `mt.color.from_oklch(lightness, chroma, hue, alpha?)` - Constructs a color from OKLCH. Chroma is normally about 0-0.4, and RGB output is constrained to 0-1.

- `mt.color.from_oklab(lightness, aAxis, bAxis, alpha?)` - Creates an RGBA color from OKLab components. RGB output is constrained to 0-1.
- `mt.color.to_oklab(color)` - Converts to `{ lightness, a, b, alpha }`. Input RGB is not clamped.
- `mt.color.to_oklch(color)` - Converts to `{ lightness, chroma, hue, alpha }`. Achromatic hue is 0.
- `mt.color.from_okhsv(hue, saturation, value, alpha?)` - Creates a color from gamut-normalized OKHSV.
- `mt.color.to_okhsv(color)` - Converts to `{ hue, saturation, value, alpha }`. Achromatic hue is 0.
- `mt.color.from_okhsl(hue, saturation, lightness, alpha?)` - Creates a color from gamut-normalized OKHSL.
- `mt.color.to_okhsl(color)` - Converts to `{ hue, saturation, lightness, alpha }`. Achromatic hue is 0.
- `mt.color.lerp_oklab(from, to, t)` - Interpolates in Cartesian OKLab coordinates.
- `mt.color.lerp_oklch(from, to, t, hueMethod?)` - Interpolates in OKLCH. `hueMethod` is `"short"` (default) or `"long"`.
- `mt.color.lerp_okhsv(from, to, t)` - Interpolates in OKHSV along the shortest hue path.
- `mt.color.lerp_okhsl(from, to, t)` - Interpolates in OKHSL along the shortest hue path.

### 10. Style Inheritance

Fill, stroke, shadow, blur and texture are inherited through three tiers: `ctx.global`, the owning character, and
the part. An element's `use` flag replaces the whole group it inherits, so `shadow.use` switches the shadow color,
its blur, and its glow together. The resolve functions return the group an element is drawn with:
`mt.color.resolve_fill`, `mt.shadow.resolve`, `mt.blur.resolve`, `mt.stroke.resolve` and `mt.texture.resolve`.

With no `options` they return the final value of the target: for a part this includes its own override, and for a
character it does not include the overrides of its parts. `options.level` stops the inheritance at an earlier tier:

- `"global"` : The frame's value, `ctx.global`
- `"character"` : The value after the owning character's override
- `"part"` : The value after the part's override (a part's default)

A character's default level is `"character"`, and a level below the target's own tier is an error.

All of them are available in `OnLayout` and `OnPath`, and the returned colors are new tables, so modifying them
does not affect the original settings.

Arguments of every resolve function:

- `ctx` (`table`) Current OnLayout or OnPath context
- `target` (`character | part`) An element of `ctx.chars` or `ctx.parts`
- `options` (`table` default `nil`) `{ level = "global" | "character" | "part" }`

#### `mt.shadow.resolve(ctx, target, options?)`

Resolves the shadow. Returns `{ color, blur_x, blur_y, glow }`: the shadow color, the horizontal and vertical blur in em, and the glow strength.

#### `mt.blur.resolve(ctx, target, options?)`

Resolves the blur of the text itself. Returns `{ amount_x, amount_y, glow, keep_sharp }`: the blur in em, the glow strength, and whether the text is kept sharp over its blur as a light.

#### `mt.stroke.resolve(ctx, target, options?)`

Resolves the stroke. Returns `{ width, gap, color, outer_width, outer_color }`. `order`, `join` and `miter_limit`
exist only on `ctx.global.stroke`.

#### `mt.texture.resolve(ctx, target, options?)`

Resolves the texture. Returns `{ type, p1, p2, p3, p4, p5, color }`.

### 11. Easing

`mt.ease.<name>(t)` accepts progress `t` (normally 0-1) and returns eased progress.
A typical use is to add character to the linear progress returned by `mt.stagger` or `mt.cycle`.
Except for `mt.ease.cubic_bezier`, the input `t` is not clamped automatically. To constrain it to 0-1, pass it through `mt.saturate` first.

Names combine a curve type and a direction.

- `in_` - Acceleration (starts slowly and ends quickly). Suitable for exits
- `out_` - Deceleration (starts quickly and stops slowly). Suitable for entrances
- `in_out_` - Accelerates in the first half and decelerates in the second

- Linear : Constant speed (no change)
- Quad : Gentlest acceleration and deceleration
- Cubic : Standard acceleration and deceleration. Start here when unsure
- Quart : Steeper than Cubic
- Sine : Extremely gentle easing derived from a sine wave
- Circ : Circular-arc curve that rises sharply at the endpoint
- Expo : Extremely strong exponential easing
- Back : **Overshoots once and then returns** (extends outside 0-1)
- Elastic : **Oscillates like a spring before settling** (extends outside 0-1)
- Bounce : Bounces as if against a floor

Note that Back and Elastic can return values outside the 0-1 range; that excursion is the essence of their effect.

Every function below takes one argument `t` (`number`, progress, not clamped) and returns a `number`, except `mt.ease.cubic_bezier`, whose signature is listed with it.

Predefined functions (`mt.ease.<name>(t)`): `linear`, plus `{in, out, in_out}_{quad, cubic, quart, sine, circ, expo, back, elastic, bounce}` (28 functions total). Edge behavior: `in_expo` returns `0` for `t <= 0`; `out_expo` returns `1` for `t >= 1`; `in_elastic` / `out_elastic` return `t` unchanged for `t <= 0` or `t >= 1`; `back` and `elastic` overshoot outside `0..1`. Custom curve: `mt.ease.cubic_bezier(x1, y1, x2, y2, t)` (CSS-compatible).

The three `circ` functions contain a square root, so normally constrain `t` to 0-1 before use.

##### `mt.ease.cubic_bezier` arguments

- `x1` / `y1` (`number`) First control point
- `x2` / `y2` (`number`) Second control point
- `t` (`number`) Progress. Fixed at `0` when `t <= 0` and at `1` when `t >= 1`

When using it as a CSS-compatible monotonic timing curve, keep `x1` and `x2` within 0-1.

```lua
-- Same curve as CSS ease-in-out
local eased = mt.ease.cubic_bezier(0.42, 0.0, 0.58, 1.0, progress)
```

### 12. Reflow and Line-Based Grouping

#### `mt.layout.flow_scaled(ctx, options?)`

Moves characters by what their `scale` and `stretch` changed, so each line flows as if every character were set at its scaled size. The move is added to `offset_x` and `offset_y`: offsets written before the call and the Inspector's Offset are kept, and an offset you add to move a character gives the same picture whether you add it before or after the call.

- Along the line (to the right in horizontal text, down a column in vertical text), each target takes its advance times the magnitude of its scale (`|scale * stretch_x|`; `|scale * stretch_y|` in vertical text), then the spacing the host shaped after it (kerning, tracking, margins) and `gap`. A negative scale or stretch mirrors the character, and the characters after it still follow in the same direction.
- A scaled character keeps its baseline (the column axis in vertical text), unless `baseline` is `false`.
- Rotation and mirroring happen about the pivot, where the character stands, and move nothing unless `rotation` says otherwise. The pivot is not changed.
- Each line (column in vertical text) is handled on its own.

Each call adds its move again, so call it once per OnLayout, after the writes to scale, stretch and rotation. Moves
that add to the offsets (offset_x = offset_x + d) can come before or after the call. With every scale at 1, no gap
and rotation "ignore", it moves nothing.

ARGS
- `ctx` (`table`) `OnLayout` context
- `options` (`table` default `nil`) Targets, anchor, gap, baseline and rotation

##### `options`

- `targets` (`table` optional, All characters) 1-based character indices to move. Their order and repeats do not matter. A character between targets counts with its scaled advance but is not moved
- `anchor` (`string` or `integer` optional, After the line's alignment) What stays in place: `"start"`, `"end"` or `"center"` of each line's run of targets, where it is with every scale at 1, or the index of a target, which does not move along its line (the other lines use the default). The default is `"start"`, `"center"` or `"end"` after Horizontal Alignment (left, center, right), or in vertical text after Vertical Alignment (top, center, bottom; Baseline counts as center)
- `gap` (`number` em default `0`) Extra space between adjacent characters, in units of the font size as tracking is. The characters' scale does not change it
- `baseline` (`boolean` default `true`) `false` leaves the cross axis (up and down in horizontal text, left and right in vertical text) alone: scaling across the line then happens about the pivot
- `rotation` (`string` default `"ignore"`) `"ignore"`: rotation does not change the flow. `"2d"`: a character with an outline takes the length along the line of its bounding box turned by `rotation`, plus the space before and after the box in its advance times the magnitude of its scale, never less than 0; the turned box starts that scaled space before it after the start of the character's place; a blank takes its scaled advance. `"3d"`: the same, with the box turned by `rotation`, `yaw` and `pitch` and measured without perspective; the camera and the Global rotation do not count, and in a preset without 3D, or while `ctx.output.force_disable_3d_projection` is on, it is the same as `"2d"`

RET none

##### Changes

Adds to `offset_x` and `offset_y` of the targets. Two calls in one `OnLayout` on the same character add the move twice; the simulator warns about it.

ERRORS

- Call it in `OnLayout`.
- `targets` must be a list of integer character indices from 1 to `ctx.char_count`.
- `anchor` must be `"start"`, `"center"`, `"end"` or the index of a target.
- `gap` must be a finite number.
- `baseline` must be a boolean.
- `rotation` must be `"ignore"`, `"2d"` or `"3d"`.

```lua
function OnLayout(ctx)
    for index, character in ipairs(ctx.chars) do
        character.scale = character.scale * (1.0 + 0.5 * math.sin(ctx.time * 4.0 + index))
        character.rotation = character.rotation + 90.0 * mt.saturate(ctx.time - index * 0.1)
    end
    -- Keep the line's alignment, and make room for the turned characters
    mt.layout.flow_scaled(ctx, { rotation = "2d", gap = 0.05 })
end
```

#### `mt.layout.group_by_line(ctx)`

Groups shaped characters by `line_index` and returns them in the host's reading order.
The groups represent lines in horizontal writing and columns in vertical writing. It does not modify layout or character properties.

ARGS
- `ctx` (`table`) `OnLayout` context

RET
- `table` -- Array containing one group per `line_index`, ordered by typeset line/column order

Each group has the following fields.

- `line_index` : `integer` : Index of the line/column corresponding to the group
- `item_count` : `integer` : items : Number of characters in the group
- `items` : `table` : Array of characters in reading order

```lua
local columns = mt.layout.group_by_line(ctx)
for columnOrder, column in ipairs(columns) do
    for indexInColumn, character in ipairs(column.items) do
        local start = (columnOrder - 1) * 0.2 + (indexInColumn - 1) * 0.05
        character.opacity = character.opacity * mt.saturate((ctx.time - start) / 0.4)
    end
end
```

### 13. Canvas Position, Distance, and Pivot

#### `mt.layout.place_2d(ctx, item, canvasX, canvasY)`

Precisely places the anchor of a character, part, or shape at a canvas normalized position **before 3D, camera, projection, and Deform are applied**. It composes and inverts the `offset` / `pivot` / `rotation` / `scale` / `stretch` of the target's parent hierarchy (Global -> owning character -> part for text; ancestor shapes -> shape for shapes) using the same pixel coordinates for a non-square canvas as Native rendering.

- Character anchor: natural ink bounds center `geometry.bounds_center_x/y`
- Part anchor: part-local natural center (the local origin of the rendered path)
- Shape anchor: the shape's position, the origin of its path (the canvas center until offset). Shapes sit outside `ctx.global`, and child shapes invert their parent-shape transform hierarchy

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Target character, part or shape
- `canvasX` / `canvasY` (`number` canvas normalized position) Destination coordinates

RET (multiple values)
1. `number` canvas normalized displacement -- The assigned `offsetX`
2. `number` canvas normalized displacement -- The assigned `offsetY`

##### Changes

Directly updates the target's `offset_x` and `offset_y`.

ERRORS

While `scale * stretch` is 1/1000 or more in every direction in the transform the target is placed under (the Global for a character, the Global and the owning character for a part, the parent shape for a shape), the target is placed exactly. In a direction where it is smaller (a parent collapsed to 0 or a tiny value), the parent reaches only a line or a point, and the target goes to the reachable point nearest the target position: the part it cannot reach shrinks smoothly with the scale. Along a direction the innermost parent (the Global for a character, the owning character for a part, the parent shape for a shape) scales by 0, the `offset` does not change; under a level further out scaled by 0, rounding can put an `offset` of less than a pixel along the collapsed direction. The returned values stay finite and continuous as the scale passes through 0 and changes sign, but between 0 and 1/1000 the returned offset can be large (up to about 500,000 times the distance to the target): take care when using it for another item. A collapsed parent does not raise an error, nor does a `scale * stretch` of 0 on the target itself.

```lua
mt.layout.place_2d(ctx, ctx.chars[1], 0.8, 0.8)
mt.layout.place_2d(ctx, ctx.parts[1], 0.5, 0.5)
```

#### `mt.layout.get_canvas_position_2d(ctx, item)`

Gets the current Canvas coordinates `(canvasX, canvasY)` of a character, part or shape anchor before 3D transforms, in the normalized Y-up coordinate system from 0.0 to 1.0. The function automatically determines whether `item` is a character (`ctx.chars[i]`), a part (`ctx.parts[j]`) or a shape (`ctx.shapes[k]`, anchored at its position).

For a character or part, the result is in post-global canvas space. Do not write it into `offset_*`: `ctx.global` would scale and rotate it a second time.
Convert it with `mt.layout.canvas_to_offset_2d`, or place the item with `mt.layout.place_2d`.

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Target character, part or shape

RET (multiple values)
1. `number` canvas normalized position -- Anchor `canvasX`
2. `number` canvas normalized position -- Anchor `canvasY`

#### `mt.layout.match_pose(ctx, destination, source, options?)`

Synchronizes the current pose of `source` to a destination of the same kind. It accepts two Characters,
or two Parts owned by the same Character. It is available only in `OnLayout`. The application order is size,
rotation, depth, opacity, then position.

It does not accept a shape (`ctx.shapes[i]`).

- `position` (boolean default `true`) Synchronize the pre-3D canvas position
- `position_delta_x` / `position_delta_y` (number default `0.0`) Untransformed-em displacements along the source-local X/Y axes
- `rotation` (boolean default `true`) Synchronize 2D rotation
- `rotation_offset` (number default `0.0`) Degrees added after synchronization
- `size` (string default `"copy"`) `"none"` / `"copy"` / `"match_bounds"`
- `size_scale_x` / `size_scale_y` (number default `1.0`) Per-axis multipliers; 0 collapses the axis and a negative value mirrors it
- `depth` (boolean default `true`) Synchronize `z` / `yaw` / `pitch`
- `z_offset` (number default `0.0`) Canvas-normalized displacement added to Z after synchronization
- `yaw_offset` / `pitch_offset` (number default `0.0`) Angles in degrees added after synchronization
- `opacity` (boolean default `false`) Synchronize opacity
- `opacity_scale` (number default `1.0`) Opacity multiplier; a negative value is treated as 0

`match_bounds` applies the ratio of the natural bounds widths and heights to stretch. When a source ink-bounds
axis is zero, it uses the logical character cell: horizontal advance for X in horizontal writing, vertical
advance for Y in vertical writing, and one em for a zero advance or the cross axis. Parts have no advance and
use one em. A zero destination-bounds axis keeps its existing effective scale while the other axis and pose
still synchronize. The destination pivot is not changed.

A `size_scale` of 0 collapses the axis and a negative one mirrors it. The position is matched in the space of the
parent the source and destination share, so it does not depend on the parent's scale. While a character is collapsed to
0 or to a tiny value, or mirrored by a negative one, `match_pose` with `position = true` still works on its parts, and
their `offset_x` and `offset_y` are the values they take with the character at a scale of 1.

Position deltas use 1.0 as one untransformed em on both axes and do not use screen-fixed X/Y axes. For a Character they pass through the Global and source
Character rotation, scale, and stretch. For a Part they additionally pass through the owning Character and
source Part pose. Rotating or scaling the source therefore changes the delta direction and length.
`rotation_offset` and `size_scale` adjust the destination and are not included in the delta transform. Passing `destination == source`, incompatible target kinds (including Parts from different Characters), or an unknown option key raises an error.

```lua
mt.layout.match_pose(ctx, ctx.chars[4], ctx.chars[1], {
    size = "match_bounds",
    size_scale_x = 1.15,
    size_scale_y = 1.2,
    position_delta_y = -0.75,
})
```

#### `mt.layout.canvas_to_offset_2d(ctx, item, canvasX, canvasY)`

Calculates and returns the `offset_x` and `offset_y` required to place a character, part or shape at the specified Canvas coordinates `(canvasX, canvasY)` before 3D transforms, without rewriting the properties themselves. The type is detected automatically from the character, part or shape passed as `item`; for a child shape the offset is in the parent's space.

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Target character, part or shape
- `canvasX` / `canvasY` (`number` canvas normalized position) Destination coordinates

RET (multiple values)
1. `number` canvas normalized displacement -- Required `offsetX`
2. `number` canvas normalized displacement -- Required `offsetY`

The target's fields are not modified.

ERRORS

While `scale * stretch` is 1/1000 or more in every direction in the parent hierarchy being inverted, the offset is exact. In a direction where it is smaller (a parent collapsed to 0 or a tiny value), it is the offset of the reachable point nearest the target, as `mt.layout.place_2d` places it. The values are finite, continuous as the scale passes through 0, and never an error. Between 0 and 1/1000 the offset can be large (up to about 500,000 times the distance to the target): take care when using it for another item.

#### `mt.layout.radial_distance(ctx, canvasX, canvasY, centerX?, centerY?)`

Returns the distance from the center of a radial effect to the specified Canvas coordinates. If `centerX` / `centerY` are omitted, the center of the screen `(0.5, 0.5)` is used.

ARGS
- `ctx` (`table`) Context containing canvas information
- `canvasX` / `canvasY` (`number` canvas normalized position) Coordinates to measure
- `centerX` / `centerY` (`number` canvas normalized position default `0.5`) Center of the effect

RET
- `number` Ratio of canvas height -- Aspect-ratio-corrected distance from the center

> [!IMPORTANT]
> **The aspect ratio is corrected.** In normalized Canvas coordinates, a physical length of 1.0 differs between the horizontal and vertical axes. If distance is calculated simply as `sqrt(dx^2 + dy^2)`, intended concentric circles become **squashed into ellipses** in a wide project such as 16:9. This function corrects the horizontal direction by multiplying it by `ctx.canvas.aspect_ratio`, so the returned distance is always based on true circles.

```lua
-- A ripple expanding from the center. The crest passes each character according to its distance
for index = 1, ctx.char_count do
    local character = ctx.chars[index]
    local geometry = character.geometry
    local radius = mt.layout.radial_distance(ctx, geometry.bounds_center_x, geometry.bounds_center_y)
    local crest = mt.falloff(radius - waveFront, 0.2)
    character.offset_y = character.offset_y + crest * 0.08
end
```

#### `mt.layout.pivot_at_2d(ctx, item, anchor)`

Automatically determines whether the target is a character or part and sets its pivot to a semantic 2D position. It corrects `offset_x/y` by the difference between the local 2D matrices before and after the change, so the current pose before 3D application from rotation, scale, and stretch does not move.
Global is not supported. Preserving the visual result after yaw, pitch, z, camera, or projection is outside its scope.

It does not accept a shape (`ctx.shapes[i]`).

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Target character or part
- `anchor` (`string`) Name of the semantic 2D position to set

RET none

##### Changes

Sets the target's `pivot_x` and `pivot_y`, then corrects `offset_x` and `offset_y` so the pose does not move.

##### `anchor`

Characters and parts share these anchors:

- `"center"`: center of the ink bounds
- `"top"` / `"bottom"`: horizontal center at the top/bottom edge of the ink bounds
- `"left"` / `"right"`: left/right edge at the vertical center of the ink bounds
- `"top_left"` / `"top_right"` / `"bottom_left"` / `"bottom_right"`: corresponding corner of the ink bounds

Characters additionally support these anchors:

- `"baseline_left"` / `"baseline"` / `"baseline_right"`: left edge/center/right edge of the ink bounds on the horizontal baseline
- `"typesetting_origin"`: character-cell left edge on the horizontal baseline
- `"vertical_start"` / `"vertical_center"` / `"vertical_end"`: vertical column axis at the character-cell start/center/end

Pivot values are not 0-1 ratios within the bounds. `0.5` is the natural center; X is displacement as a ratio of canvas width, and Y is displacement as a ratio of canvas height. This function converts the bounds dimensions, character typesetting origin, and differing natural centers of characters and parts into pivot units.

```lua
mt.layout.pivot_at_2d(ctx, character, "top")
character.rotation = character.rotation + math.sin(ctx.time * 3.0) * 8.0
```

### 14. Bounds After 2D Transforms

#### `mt.layout.measure_bounds_2d(ctx, targets?, targetType?, space?)`

Transforms the natural bounding rectangles of the specified targets through the complete Global -> character -> part 2D hierarchy, then returns canvas-axis-aligned bounds enclosing all their vertices. When characters are specified, the natural bounds of their owned parts are combined; characters with no parts use the character's natural bounds. Call it after writing the target fields.

`space` defaults to `"canvas"`. `"before_global_rotation"` removes only Global rotation around position + pivot while measuring; scale, stretch, individual transforms, and layout are preserved. Results remain Canvas-normalized Y-up coordinates. To draw in that frame, rotate the resulting geometry back around the same Global rotation center. Context and Inspector values are never modified.

These bounds are **before 3D, camera, projection, and Deform are applied**. They do not include stroke or shadow overhang, nor path-tight bounds for outlines containing whitespace within their natural bounding rectangle. For this stage and definition, the result is not an approximation: it incorporates rotation, pivot, negative stretch, parent-character transforms, and Global transforms.

The result is in post-global canvas space. Do not write it, or a difference of two results, into `offset_*`: `ctx.global` would scale and rotate it a second time.
Apply a measured position with `mt.layout.place_2d` or `mt.layout.canvas_to_offset_2d`. It does not accept a shape.

ARGS
- `ctx` (`table`) `OnLayout` context
- `targets` (`table | nil` optional, All) Array of 1-based character or part indices. `nil` selects every target of the requested type
- `targetType` (`string` default `"character"`) Target type: `"character"` or `"part"`
- `space` (`string` default `"canvas"`) `"canvas"` or `"before_global_rotation"`

RET (one of)
- `table` -- Bounds enclosing all valid targets
- `nil` -- If there are no valid targets

The bounds table has the following fields. All coordinate systems are Y-up.

- `left` / `right` : `number` : canvas normalized position : Left and right edges
- `bottom` / `top` : `number` : canvas normalized position : Bottom and top edges
- `center_x` / `center_y` : `number` : canvas normalized position : Center of the bounds
- `width` / `height` : `number` : Ratio of canvas width / height : Width and height of the bounds

ERRORS

Selecting all targets by omitting `targets` is available.
`targetType = "character"` selects every character, while `"part"` selects
every part. An empty table `{}` does not select all; it selects
nothing and returns `nil`.

All-character selection includes characters with no parts and uses their
natural character bounds. All-part selection includes only elements present
in `ctx.parts`. Visibility, opacity, and write-on state do not affect target
selection; this function measures the specified geometry.

```lua
local bounds = mt.layout.measure_bounds_2d(ctx, {1, 2, 3})
if bounds then
    mt.layout.place_2d(ctx, ctx.chars[4], bounds.center_x, bounds.top + 0.05)
end

local allCharacterBounds = mt.layout.measure_bounds_2d(ctx)
local allPartBounds = mt.layout.measure_bounds_2d(ctx, nil, "part")
```

### 15. Camera Helpers

These functions work through the camera that views an element: the text's camera (`ctx.camera`) for a character or a part, and the camera a shape names (`camera = "text"` or a number from `ctx.cameras`). A shape with no camera is an error. They read the camera as it stands when they are called, so write the camera first.

A point of an element's space is given as a pre-3D canvas position (what `mt.layout.place_2d` takes) and a depth `z` in canvas heights (what `item.z` holds, positive away from the camera). "On the screen" means after 3D, the camera, and the projection; the screen positions they return are canvas normalized positions too.

A `scale * stretch` of 0, a negative one or a tiny one above the element is not an error: the values they return and write stay finite. The stretch of the level the element hangs from directly (the Global for a character, the character for a part, the parent shape for a shape) does not change the answers. Under a collapsed level further out, they answer for the reachable point nearest the one asked about, so with a level further out collapsed on one axis and `yaw` or `pitch` on the level the element hangs from, the answers for a point other than the element's own are not continuous near a scale of 0.

Write `ctx.camera` / `ctx.cameras[n]` before calling these. When text is unprojected, `canvas_to_screen` returns unchanged coordinates, `screen_scale` returns `1`, `above_on_screen` shifts straight up by `rise`, and `face_camera` sets `yaw = pitch = 0` while turning in 2D only (shared-camera shapes stay projected).

#### `mt.layout.canvas_to_screen(ctx, item, canvasX, canvasY, z?)`

Returns where a point of the element's space lands on the screen. A point nearer than the camera's near limit, behind the camera included, is not drawn, but it is taken at the near limit, so the result is always a number. An element none of which lies past the near limit is not drawn, so only what is attached to it would show. Use it to attach something fixed to the canvas (a shape with no camera, a leader line) to a point that the camera moves.

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Character, part, or shape under a camera; it picks the camera and the space
- `canvasX` / `canvasY` (`number` canvas normalized position) The point, before 3D
- `z` (`number` canvas height ratio default `0`) Depth of the point

RET (multiple values)
1. `number` canvas normalized position -- Screen X
2. `number` canvas normalized position -- Screen Y (Y-up)

```lua
local x, y = mt.layout.get_canvas_position_2d(ctx, ctx.shapes[pin])
mt.layout.place_2d(ctx, ctx.shapes[badge], mt.layout.canvas_to_screen(ctx, ctx.shapes[pin], x, y, ctx.shapes[pin].z))
```

#### `mt.layout.screen_scale(ctx, item, canvasX, canvasY, z?)`

Returns how many times its size something facing the camera appears at a point of the element's space: the focal length over the depth from the camera. It is `1` on the canvas plane under the default camera, and `zoom / distance_scale` at the camera's look-at point. Divide a `scale` by it to keep a label the same size on the screen while the camera moves.

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Character, part, or shape under a camera; it picks the camera and the space
- `canvasX` / `canvasY` (`number` canvas normalized position) The point, before 3D
- `z` (`number` canvas height ratio default `0`) Depth of the point

RET
- `number` multiplier -- Apparent size of one unit facing the camera at that point

```lua
local x, y = mt.layout.get_canvas_position_2d(ctx, label)
label.scale = label.scale / mt.layout.screen_scale(ctx, label, x, y, label.z)
```

#### `mt.layout.above_on_screen(ctx, item, canvasX, canvasY, rise, z?)`

Returns the point `rise` canvas heights above a foot point toward the top of the screen, at the foot's distance from the camera, in the element's space. On the screen it lands straight above the foot, `rise * screen_scale * canvas.height` pixels away. It does not turn the element; use `mt.layout.face_camera` with `rise` to stand it up as well.

ARGS
- `ctx` (`table`) `OnLayout` context
- `item` (`table`) Character, part, or shape under a camera
- `canvasX` / `canvasY` (`number` canvas normalized position) The foot, before 3D
- `rise` (`number` canvas height ratio) How far above the foot, toward the top of the screen
- `z` (`number` canvas height ratio default `0`) Depth of the foot

RET (multiple values)
1. `number` canvas normalized position -- X for `mt.layout.place_2d`
2. `number` canvas normalized position -- Y for `mt.layout.place_2d`
3. `number` canvas height ratio -- Depth for `item.z`

```lua
local x, y, z = mt.layout.above_on_screen(ctx, ring, cityX, cityY, 0.05)
mt.layout.place_2d(ctx, ring, x, y)
ring.z = z
```

#### `mt.layout.face_camera(ctx, itemOrItems, options?)`

Turns an element, or a list of elements as one board, to face its camera (a billboard): its face becomes parallel to the screen and its top points to the top of the screen. It undoes only the rotations above the element: when the product of the `scale` values above it is negative, that flip stays, and the element's top points to the bottom of the screen. It writes `rotation`, `yaw`, `pitch`, `offset_x`, `offset_y` and `z`, and leaves `scale`, `stretch_*` and `pivot_*` alone.

- One element turns where it is placed: with `rise` at `0`, it stays at the same place on the screen.
- A list stands as one board on a foot. Each element keeps its distance from the foot on the canvas before 3D, so a line of characters keeps its baseline instead of each character turning about its own center. A difference in `z` stays a difference in depth along the view, scaled by the size (absolute value) of the product of the `scale` values above the element, as its distance on the canvas is; a negative product reverses the distance on the canvas but not the difference in depth. All the elements of a list must be under one camera; characters and shapes with `camera = "text"` can be mixed.
- The turn is exact when everything above the element (the parent shapes; for a character, the Global; for a part, the Global and its character) has a stretch of `1`; a `scale` of any value keeps the face parallel to the screen, since a scale reaches depth as it does the plane. Under a stretch other than `1` the position is still exact, but the element is turned by the turns above it only, and the stretch does not reach depth.
- A stretch of `0` or a tiny value above the element is not an error. For one element with `rise` at `0`, the values it writes do not depend on the stretches above. Where a collapsed level cannot reach the foot or the risen point, the element goes to the reachable point nearest it.

Pass a whole line of characters as one list to keep the line straight; facing each character on its own turns it about its own center and breaks the baseline.
Call it after writing ctx.camera and after placing the elements: it reads where they are.

ARGS
- `ctx` (`table`) `OnLayout` context
- `itemOrItems` (`table`) A character, part, or shape under a camera, or a list of them
- `options` (`table | nil` default `nil`) Board options

- `rotation` (`number` degree default `0`) Turn on the screen, clockwise positive; the board turns as one
- `rise` (`number` canvas height ratio default `0`) How far the board stands above its foot, toward the top of the screen
- `foot_x` / `foot_y` (`number` canvas normalized position optional, middle of the elements) The board's foot, before 3D. Give both or neither. Its depth is that of the first element

ERRORS

A shape with no camera, an empty list `{}`, a list under two cameras, an unknown option, a value that is not a finite number, or only one of `foot_x` / `foot_y` raises an error. A parent stretched to `0` (one that has lost its size) does not.

```lua
-- Stand a city's name and its pin up from the map, facing a camera that looks down on it.
mt.layout.face_camera(ctx, lineCharacters, { rise = 0.05, foot_x = cityX, foot_y = cityY })
mt.layout.face_camera(ctx, ctx.shapes[pin])
```

### 16. Alignment on Paths

#### `mt.layout.queue_on_path(ctx, path, options?)`

Arranges characters (or parts) on a path created by `mt.path.arc_length` **in reading order**, and returns the distance ratio (0-1) occupied by each element.

Spacing is derived from the origin spacing that the **host actually typeset**. Parameter settings such as `tracking`, per-character `margins`, and kerning are therefore reflected directly in the character advance along the path. `options.gap` is **additional spacing** added on top of that, so when `gap` is `0`, elements are arranged according to the host's character advance.

ARGS
- `ctx` (`table`) `OnLayout` context
- `path` (`table`) Return value of `mt.path.arc_length`
- `options` (`table` default `nil`) Placement settings
- `options.align` (`string` default `"end"`) Position at which to place the string. Specify `"end"`, `"start"`, or `"center"`
- `options.gap` (`number` Ratio of canvas width (horizontal) / canvas height (vertical) default `0.0`) Additional spacing added to the host's character advance
- `options.mode` (`string` default `"horizontal"`) Host typesetting direction: `"horizontal"` or `"vertical"`
- `options.target_type` (`string` default `"character"`) Target type: `"character"` or `"part"`
- `options.targets` (`table` optional, All elements) Array of target indices in reading order

RET
- `table` 0-1 -- `slots` array indexed like `ctx.chars` or `ctx.parts`, providing the distance ratio occupied by each element on the path

`slots` represents positions on the path, not animation progress.

##### Direction of Travel and Reading Order

Slots are assigned in **ascending distance along the direction of travel**. The reference is the path's direction, not left and right on the screen. If `targets` is omitted, slots are assigned by ascending index; therefore, if the path travels from left to right, this directly produces screen reading order.

> [!IMPORTANT]
> **On a path traveling from right to left, ascending distance corresponds to decreasing x.** Therefore, when `targets` is omitted, character 1 is placed farthest right and character N farthest left, making the string appear **reversed on screen**.
> To produce a left-to-right-readable arrangement, pass `targets` in **reverse reading order**.

```lua
-- Preserve screen reading order on a path traveling from right to left
local targets = {}
for index = ctx.char_count, 1, -1 do
    targets[#targets + 1] = index
end
local slots = mt.layout.queue_on_path(ctx, path, { targets = targets })
```

This is a tradeoff (`targets` -> on-screen arrangement -> front of queue): the following two properties cannot both be satisfied on a reversed path. Choose according to the use case.

- Omitted (ascending index) : Reversed (read right -> left) : Character 1
- Reverse reading order : Correct (read left -> right) : Last character

`align` is likewise relative to the direction of travel. `"end"` places the end of the string at the **end of the path**, so on a path traveling right to left, the end of the string appears on the **left side** of the screen.

- Left -> right : Right side of the screen
- Right -> left : Left side of the screen

```lua
-- Use case 1: Arrange text along a path (stationary)
local path = mt.path.arc_length(kPathPoints, ctx.canvas.aspect_ratio)
local slots = mt.layout.queue_on_path(ctx, path, { gap = 0.004 })
for index = 1, ctx.char_count do
    local x, y, heading = path:at_distance(slots[index])
    ctx.chars[index].rotation = ctx.chars[index].rotation + heading
    mt.layout.place_2d(ctx, ctx.chars[index], x, y)
end
```

```lua
-- Use case 2: Travel along the path and stop at each character's own slot (the queue brakes)
local path = mt.path.arc_length(kPathPoints, ctx.canvas.aspect_ratio)
local slots = mt.layout.queue_on_path(ctx, path, { align = "end" })
local progress = mt.ease.out_cubic(mt.saturate(ctx.time / 3.2))
for index = 1, ctx.char_count do
    -- math.min implements the queue's stopping behavior itself: the leader reaches the end, while each follower stops at its own position
    local x, y, heading = path:at_distance(math.min(progress, slots[index]))
    ctx.chars[index].rotation = ctx.chars[index].rotation + heading
    mt.layout.place_2d(ctx, ctx.chars[index], x, y)
end
```

> [!NOTE]
> If the string's total length exceeds the path length, distance ratios are clamped to 0 and 1, causing **characters to overlap**.
> When placing long text on a short path, use `path:length()` to confirm that it fits.

### 17. Motion Paths

These curve-evaluation APIs represent motion along control points, such as "flowing in" or "landing along an arc."

The coordinate system is not fixed. Points are plain `{ x, y }` tables. The functions accept whichever coordinate system the caller passes, such as normalized offset coordinates, canvas pixels, or character-local coordinates, and return values in the same coordinate system.

> [!NOTE]
> **When adding returned values to `offset_x` / `offset_y`, specify the points as displacements from the character's position, in the units of the canvas normalized displacement (`0` is no displacement).** In the example below, the landing point is `{ x = 0, y = 0 }`, so `character.offset_x = character.offset_x + x` lands at the natural position, including the Inspector offset. To place the character at an absolute canvas position instead, convert that position with `mt.layout.canvas_to_offset_2d` and assign the result, which is a complete offset rather than a displacement.

Every function returns four values: `x, y, tangentX, tangentY`. `tangentX` / `tangentY` are raw, unnormalized derivatives that also include travel speed. To obtain a heading for `rotation` from Y-up points, use `mt.direction_to_rotation_2d(tangentX, tangentY)` (for offset units, pass `ctx.canvas.aspect_ratio` as the third argument); `math.atan(tangentY, tangentX)` is counterclockwise and mirrors the heading; to obtain a unit vector, divide by `local length = math.sqrt(tangentX^2 + tangentY^2)`.

#### `mt.path.bezier(p0, p1, p2, p3, t)`

Returns the coordinates and tangent on a cubic Bezier curve defined by four points.

ARGS
- `p0` (`table` coordinates) Starting point `{ x, y }`
- `p1` (`table` coordinates) Control point near the start `{ x, y }`
- `p2` (`table` coordinates) Control point near the end `{ x, y }`
- `p3` (`table` coordinates) End point `{ x, y }`
- `t` (`number` 0-1) Position on the curve. Values outside the range are not clamped and are extrapolated unchanged

RET (multiple values)
1. `number` As defined by the input coordinates -- `x` on the curve
2. `number` As defined by the input coordinates -- `y` on the curve
3. `number` As defined by the input coordinates -- Tangent `tangentX`
4. `number` As defined by the input coordinates -- Tangent `tangentY`

```lua
-- Make the character follow an arc and land at its own natural position (the control points are displacements from it)
local p0 = { x = 0.0, y = -0.3 }
local p1 = { x = -0.2, y = 0.1 }
local p2 = { x = 0.0, y = 0.0 }
local p3 = { x = 0.0, y = 0.0 }
local progress = mt.saturate(mt.stagger(ctx.time, index, 0.05, 0.6))
local x, y = mt.path.bezier(p0, p1, p2, p3, mt.ease.out_cubic(progress))
character.offset_x = character.offset_x + x
character.offset_y = character.offset_y + y
```

#### `mt.path.catmull_rom(points, t)`

Returns the coordinates and tangent on a Catmull-Rom spline passing through any number of control points. Unlike a Bezier curve, this curve passes exactly through every point in the list.

ARGS
- `points` (`table` coordinates) 1-based array containing at least two `{ x, y }` points through which the curve passes
- `t` (`number` 0-1) Progress across the entire curve. Clamped to 0-1

RET (multiple values)
1. `number` As defined by the input coordinates -- `x` on the curve
2. `number` As defined by the input coordinates -- `y` on the curve
3. `number` As defined by the input coordinates -- Tangent `tangentX`
4. `number` As defined by the input coordinates -- Tangent `tangentY`

ERRORS

`points` must contain at least two points.

```lua
-- Flow the character along a trajectory passing through three predetermined points (displacements from its position)
local waypoints = {
    { x = -0.4, y = 0.3 },
    { x = 0.0, y = -0.2 },
    { x = 0.4, y = 0.3 },
}
local progress = mt.saturate(ctx.time / 1.5)
local x, y = mt.path.catmull_rom(waypoints, progress)
character.offset_x = character.offset_x + x
character.offset_y = character.offset_y + y
```

#### `mt.path.arc_length(points, aspectRatio?, options?)`

Constructs an **arc-length-parameterized** path from control points. The two functions above evaluate using curve parameter `t`, but **equal intervals of `t` are not equal distances**. Samples bunch together where the curve bends, so uses that require spacing by distance, such as queues, character advance along a path, or constant-speed motion, require a cumulative-length table. This function constructs that table once and provides distance-based lookup.

Passing `ctx.canvas.aspect_ratio` as `aspectRatio` multiplies X differences by it to equalize the meaning of distance on the horizontal and vertical axes. If omitted, distance is measured directly in normalized units, causing spacing to expand or contract on a non-square canvas.

ARGS
- `points` (`table` coordinates) 1-based control-point array. Specifying canvas normalized coordinates allows use with `mt.layout.place_2d` and `mt.layout.queue_on_path`
- `aspectRatio` (`number` default `1.0`) Aspect ratio multiplied into X-axis distances. Normally pass `ctx.canvas.aspect_ratio`
- `options` (`table` default `nil`) Settings specifying the curve type
- `options.kind` (`string` default `"catmull_rom"`) `"catmull_rom"` or `"bezier"`

`kind` is the only supported option key. The Simulator reports unknown keys, such as `knid`, at the call site. A point-count error reports the selected curve type and the number of points received. Pass numeric coordinates and aspect ratios as Lua numbers. To use a string as a number, call `tonumber` and check its result before building the path.

RET
- `table` -- Path object providing distance-based lookup

The path object has the following methods.

- `path:length()` : `number` : As defined by the input coordinates : Total path length corrected for aspect ratio
- `path:at_distance(distanceRatio)` : Three `number` values : As defined by the input coordinates, degrees : `x`, `y`, and `headingDegrees` at distance ratio 0-1

ERRORS

- `points` must contain at least two points.
- With `options.kind = "bezier"`, `points` must contain exactly four points.
- Specify `"catmull_rom"` or `"bezier"` for `options.kind`.

> [!NOTE]
> The third value returned by `at_distance` is a **clockwise heading in degrees** (`atan(-tangentY, tangentX)` on Y-up canvas coordinates; `tangentX` is not scaled by `aspectRatio`, though arc-length distance sampling is).
> It can be added directly to `rotation`. Unlike the raw tangents returned by `mt.path.bezier` / `catmull_rom`, you do not need to negate the angle yourself.

The direction **follows the direction of travel**. On a path traveling from right to left, it is approximately 180 degrees, so adding it directly to `rotation` turns characters upside down. Add `180.0` to keep them upright while preserving the slope.

```lua
-- Keep characters upright on a path traveling from right to left
character.rotation = character.rotation + heading + 180.0
```

```lua
-- Place at equal distance intervals (equal intervals of t bunch up around bends)
local path = mt.path.arc_length(kWaypoints, ctx.canvas.aspect_ratio)
for index = 1, ctx.char_count do
    local ratio = mt.distribute(index, ctx.char_count)
    local x, y, heading = path:at_distance(ratio)
    ctx.chars[index].rotation = ctx.chars[index].rotation + heading
    mt.layout.place_2d(ctx, ctx.chars[index], x, y)
end
```

### 18. Path Creation and Editing

#### `mt.svg_path(source, optionsOrSourceUnitsPerEm?)`

Converts a string in the same format as an SVG `d` attribute into a reusable, read-only path template.
As a simplified SVG-compatible implementation, it supports absolute and relative `M` / `L` / `H` / `V` / `Q` / `T` / `C` / `S` / `A` / `Z` commands and consecutive coordinate sets.

An arc `A` / `a` takes `rx ry x-axis-rotation large-arc-flag sweep-flag x y`, as in SVG. The flags may run together (`a1 1 0 00 1 1`). Radii that are too small are scaled up, negative radii use their absolute value, a zero radius draws a line, and the same start and end draws nothing. An `S` or `T` right after an arc does not reflect any arc control point. Each arc is stored as 1 to 4 cubic Bezier curves (the sweep is split into equal pieces of at most 90 degrees), so `path:map_points` sees them as `cubic` points.

ARGS
- `source` (`string`) SVG path data
- `optionsOrSourceUnitsPerEm` (`number` / `table` default `1000`) Source units per em (default `1000`), or `{ view_box, em_scale? }` (`view_box` is required in table form)

RET
- `MtDrawingPath` -- Read-only path template that can be passed to `path:assign(template)`

##### Normalization Settings

When a number is specified, it is treated as the number of source-data units per em and normalized to 1000 units (for example, use `mt.svg_path(source, 24)` to treat 24 units as 1 em).

When `view_box = { minX, minY, width, height }` is specified, the viewBox center is moved to the origin, and the longest side is scaled to `em_scale` em while preserving the aspect ratio. The default `em_scale` is `1.0`.

ERRORS

- A numeric units-per-em value must be a finite positive number.
- When passing a table, `view_box` is required, must contain four finite numbers, and its width and height must be positive.
- `em_scale` must be a finite positive number.
- `units_per_em` cannot be specified in the configuration table. Use the numeric form or `em_scale`.
- Coordinates must remain within `+/-10000000`, and a path may hold at most `65536` vertices.
- The returned template is read-only (`clear`, `assign`, `set_svg`, `move_to`, `line_to`, `quad_to`, `cubic_to`, `close`, `add_*`, and `map_points` raise an error on it).
- The simulator reports unknown settings by key and rejects strings in numeric fields.

```lua
local icon = mt.svg_path(svgPathFrom24PxIcon, {
    view_box = { 0, 0, 24, 24 },
    em_scale = 0.7,
})

function OnPath(ctx)
    for _, part in ipairs(ctx.paths:select("c1, p8-10, !p9")) do
        part.path:assign(icon)
    end
end
```

> [!IMPORTANT]
> `em_scale` is the rendered size, expressed as a multiple of 1 em. With `em_scale = 0.5`, the result is half-sized.
> In many fonts, the actual glyph face is smaller than 1 em, so the default `1.0` can cause an icon to overlap neighboring characters. In that case, lower `em_scale` or increase `ctx.global.tracking` / `ctx.global.margins` in `OnPreLayout` (or `advance_x` in `ctx.glyphs:declare`).

##### Notes

For a static SVG string, convert it with `mt.svg_path` outside the function and retain it in a `local` variable to avoid reparsing it every frame.

#### `mt.drawing_path()`

Creates an empty mutable `MtDrawingPath`. It is available at top level and in every hook. Coordinates use
Y-down part-local space where 1000 units equal 1 em. Build a shape with its construction methods
and pass it to APIs such as `ctx.glyphs:declare({ path = path })`.

```lua
local diamond = mt.drawing_path()
diamond:move_to(0, -500)
diamond:line_to(500, 0)
diamond:line_to(0, 500)
diamond:line_to(-500, 0)
diamond:close()
```

#### Basic Shape Paths

`mt.rect_path`, `mt.circle_path`, `mt.ring_path` and `mt.sector_path` create a new writable `MtDrawingPath` holding one basic shape.
`path:add_rect`, `path:add_circle`, `path:add_ring` and `path:add_sector` take exactly the same options and append the shape to an existing path as its own closed contour(s).
`mt.X_path(options)` is the same as `mt.drawing_path()` followed by `path:add_X(options)`. Each takes one options table; passing anything else is an error.

##### Common Options

- `x` / `y` (`number` Path units default `0`) Center of the shape (Y down, same coordinates as `move_to`)
- `hole` (`boolean` default `false`) `true` reverses every contour of the shape (counterclockwise). Inside a clockwise contour it becomes a hole

##### Rules

- Sizes and positions are path units (1000 = 1 em), the same as `move_to`. A size of `0.5` is almost invisible.
- Angles are in degrees. 0 is right (+X), positive is clockwise, and 90 is down.
- Outer contours run clockwise. The inner contour of a ring or an annular sector runs counterclockwise, so the nonzero fill makes it a hole. With `hole = true`, every contour of that shape is reversed.
- Zero or negative sizes, `sweep_angle = 0` and `inner_radius >= radius` add nothing and are not errors, so a size that passes through zero while animating is safe. Negative corner radii and a negative `inner_radius` count as 0.
- Errors: `options` is not a table, a required key is missing, a value is not a finite number, or a generated point is beyond +/-10000000. A read-only `mt.svg_path` template refuses `add_*`.
- Curves are cubic Beziers of at most 90 degrees each.
- `add_*` starts its own contour and closes it. Start any further lines with `move_to`.
- The start point and point order are fixed per shape. A rectangle with square corners starts at the top-left corner and goes right, down, left. A rounded rectangle starts at the left end of the top edge and goes clockwise, with one cubic per rounded corner. A circle and a ring start at the right (angle 0) and go clockwise through down, left, up. A sector starts at the center, then the start of the arc, then the arc clockwise. An annular sector starts at the start of the outer arc, goes along the outer arc, then back along the inner arc. With `hole = true`, the same start point is used in reverse order.
- The number of commands and points depends on the arguments (a corner radius of 0 emits no curve, and an arc has 1 to 4 cubics). In `map_points`, select points by `contour_index`, `command` and coordinates, not by a fixed `index`.

#### `mt.rect_path(options)`

Creates a writable path holding a rectangle centered on `(x, y)`. See Basic Shape Paths for the common options and rules.

- `width` (`number` Path units) Width. Zero or negative adds nothing
- `height` (`number` Path units) Height. Zero or negative adds nothing
- `radius` (`number` / `table` Path units default `0`) Corner radius. A number applies to all four corners; `{ top_left, top_right, bottom_right, bottom_left }` sets each corner and missing corners are 0

Corner radii that do not fit shrink by one common factor, like CSS `border-radius`. A large radius gives a capsule, or a circle when `width` equals `height`.

RET
- `MtDrawingPath` -- New writable path. Empty when nothing is added

```lua
local tab = mt.rect_path({ width = 2000, height = 800, radius = { top_left = 250, top_right = 250 } })
local capsule = mt.rect_path({ width = 3000, height = 600, radius = 10000 })
```

#### `mt.circle_path(options)`

Creates a writable path holding a circle centered on `(x, y)`. See Basic Shape Paths for the common options and rules.

- `radius` (`number` Path units) Radius. Zero or negative adds nothing

RET
- `MtDrawingPath` -- New writable path. Empty when nothing is added

```lua
-- An iris that opens as a mask
function OnLayout(ctx)
    local iris = mt.circle_path({ radius = 6000 * mt.ease.out_cubic(mt.timeline.progress(ctx)) })
    ctx.masks:clip(ctx.chars, mt.mask.from_path(iris))
end
```

#### `mt.ring_path(options)`

Creates a writable path holding a ring centered on `(x, y)`: a clockwise outer circle and a counterclockwise inner circle (when `inner_radius <= 0` and `radius > 0`, emits a single solid circle contour). See Basic Shape Paths for the common options and rules.

- `radius` (`number` Path units) Outer radius
- `inner_radius` (`number` Path units) Radius of the hole. `inner_radius >= radius` adds nothing; `<= 0` produces a single solid circle

RET
- `MtDrawingPath` -- New writable path. Empty when nothing is added

```lua
local frame = mt.ring_path({ radius = 500, inner_radius = 420 })
```

#### `mt.sector_path(options)`

Creates a writable path holding a sector (pie slice) centered on `(x, y)`. See Basic Shape Paths for the common options and rules.

- `radius` (`number` Path units) Outer radius
- `sweep_angle` (`number` Degrees) Opening angle. Positive sweeps clockwise from `start_angle`; negative sweeps counterclockwise (internally normalized to sweep clockwise from `start_angle + sweep_angle`). `0` adds nothing. `360` or more in absolute value gives a full turn without radial edges
- `start_angle` (`number` Degrees default `0`) Direction where the sector starts. 0 is right, 90 is down, -90 is up
- `inner_radius` (`number` Path units default `0`) Above 0, the center is cut out to make an annular sector. `inner_radius >= radius` adds nothing

RET
- `MtDrawingPath` -- New writable path. Empty when nothing is added

```lua
-- A circular progress gauge that starts at 12 o'clock
local gauge

function OnPreLayout(ctx)
    gauge = ctx.shapes:declare({})
end

function OnLayout(ctx)
    local progress = mt.timeline.progress(ctx)
    local shape = ctx.shapes[gauge]
    shape.path:assign(mt.sector_path({ radius = 900, inner_radius = 700, start_angle = -90, sweep_angle = 360 * progress }))
end
```

#### Drawing Path Editing API

Any mutable `MtDrawingPath` (from `mt.drawing_path()`, `mt.rect_path`/`circle_path`/`ring_path`/`sector_path`, `ctx.shapes[i].path`, or a part obtained through `ctx.paths`) can be edited with the following methods. Read-only `mt.svg_path` templates reject mutating methods. Coordinates must stay within `+/-10000000`, with at most `65536` vertices per path.

##### Coordinate System

Path coordinates use normalized Y-down local coordinates with the part center as the origin, where 1000 units equal 1 em.
They are converted automatically to the actual font size at the API boundary and therefore do not depend on Canvas resolution.

##### Applying Changes

Because `ctx.paths` is reconstructed every frame, apply `path` changes every frame.
Parts to which changes are not applied revert to the original glyph outline.

#### `path:clear()`

Deletes all commands in the path.

RET none

##### Changes

Empties the target path.

#### `path:assign(template)`

Replaces the path with a copy of another `MtDrawingPath`: a template created by `mt.svg_path`, or any path made by `mt.drawing_path`, `mt.rect_path` and the other shape functions.

ARGS
- `template` (`MtDrawingPath`) Source path to copy

RET none

##### Changes

Replaces the target's path data with a copy of the source path.

#### `path:set_svg(source)`

Parses SVG path data and replaces the target path. It accepts the same commands as `mt.svg_path`, including arcs `A` / `a`.

ARGS
- `source` (`string`) Path data in the same format as an SVG `d` attribute

RET none

##### Changes

Replaces the target path with the parsed SVG path.

#### `path:move_to(x, y)`

Adds a new subpath beginning at the specified coordinates.

ARGS
- `x` / `y` (`number` Path-local coordinates) Starting point of the subpath

RET none

##### Changes

Adds a move command to the target path.

ERRORS

Coordinates must be finite numbers.

#### `path:line_to(x, y)`

Adds a straight line from the current position to the specified coordinates.

ARGS
- `x` / `y` (`number` Path-local coordinates) End point of the line

RET none

##### Changes

Adds a line command to the target path.

ERRORS

Coordinates must be finite numbers.

#### `path:quad_to(cx, cy, x, y)`

Adds a quadratic Bezier curve from the current position to the specified end point.

ARGS
- `cx` / `cy` (`number` Path-local coordinates) Control point
- `x` / `y` (`number` Path-local coordinates) End point of the curve

RET none

##### Changes

Adds a quadratic Bezier command to the target path.

ERRORS

Coordinates must be finite numbers.

#### `path:cubic_to(cx1, cy1, cx2, cy2, x, y)`

Adds a cubic Bezier curve from the current position to the specified end point.

ARGS
- `cx1` / `cy1` (`number` Path-local coordinates) Control point near the current position
- `cx2` / `cy2` (`number` Path-local coordinates) Control point near the end point
- `x` / `y` (`number` Path-local coordinates) End point of the curve

RET none

##### Changes

Adds a cubic Bezier command to the target path.

ERRORS

Coordinates must be finite numbers.

#### `path:close()`

Closes the current subpath by connecting it to its starting point. A segment added after it without
`move_to` starts a new subpath at that same starting point.

RET none

##### Changes

Adds a close command to the target path.

#### `path:add_rect(options)`

Appends a rectangle as its own closed contour. The options are those of `mt.rect_path`; see Basic Shape Paths for the rules. There is no return value.

#### `path:add_circle(options)`

Appends a circle as its own closed contour. The options are those of `mt.circle_path`; see Basic Shape Paths for the rules. There is no return value.

#### `path:add_ring(options)`

Appends a ring as two closed contours. The options are those of `mt.ring_path`; see Basic Shape Paths for the rules. There is no return value.

#### `path:add_sector(options)`

Appends a sector as its own closed contour. The options are those of `mt.sector_path`; see Basic Shape Paths for the rules. There is no return value.

#### `path:bounds()`

Returns tight bounds including curve extrema as four values: `minimumX, minimumY, maximumX, maximumY`.
An empty path returns one `nil`. Values use the path's Y-down space where 1000 units equal 1 em. It works
wherever the path can be referenced, on both read-only templates and mutable paths. In a path with straight
segments and no curves, a move at the end of the path is left out.

#### `path:map_points(callback)`

Replaces anchors and control points in command order with the two coordinates returned by
`callback(x, y, point)`. Command kinds and counts, contours, and close state are preserved. The candidate
is committed only after every callback succeeds.
A standalone mutable path can use it wherever that path is retained; a `ctx.paths` target can use it in `OnPath`.

`point` is a reused read-only view with `index`, `command_index`, `contour_index`, `role`
(`anchor` / `control1` / `control2`), and `command` (`move` / `line` / `quad` / `cubic`). Limits are
4096 points per path and 16384 points per script execution. Arcs and shapes add many points, so they reach these limits sooner. Re-entering or modifying the same receiver
inside its callback, or returning non-finite coordinates, raises an error and leaves the path unchanged.

`command_index` counts the commands the path stores, not the letters of the SVG source. `H` and `V` are stored as `line`, `T` as `quad`, `S` as `cubic`, repeated coordinates make one command each, and `Z` counts as a command. An SVG arc is stored as 1 to 4 `cubic` commands, or one `line` for a zero radius.

The points follow the way the plugin stores the path, which can differ from the commands as written:

- A segment with no open subpath, at the start of the path or right after a close, starts a new subpath
  with a `move` point. After a close, that point is the start of the closed subpath, as in SVG. At the start
  of the path, it is `(0, 0)`: the SVG data's own `(0, 0)` (before any `view_box` mapping) for SVG data, and
  the path's `(0, 0)` for `line_to` / `quad_to` / `cubic_to`. The `move` has its own `index` and
  `command_index`, and `contour_index` goes up by one.
- A move right after a move replaces it, so only the last one is listed.
- A close with nothing to close, on an empty path or right after a close, is dropped and takes no
  `command_index`.

Start every subpath with move_to (or M) when the callback relies on point.index, command_index or contour_index; a segment after close() without move_to adds a move point.

```lua
path:map_points(function(x, y, point)
    return x, y + math.sin(point.index * 1.7 + ctx.timeline.progress * math.pi * 2) * 25
end)
```

### 19. UTF-8 Text Processing

#### `mt.text.slice(text, startChar, endChar?)`

Slices a string at UTF-8 code-point boundaries. Unlike Lua's standard byte-based `string.sub`, it does not cut through an individual UTF-8 code point. Because it does not operate on grapheme clusters, it can split combining characters or ZWJ-joined emoji in the middle of what appears to be one character.
`ctx.chars[index].text` is a cluster after shaping and does not use the same index concept as this function.

ARGS
- `text` (`string`) Target string
- `startChar` (`integer`) Starting code-point index (1-based, inclusive; values `< 1` clamp to `1`, not counted from the end like `string.sub`)
- `endChar` (`integer` optional, End) Ending code-point index (1-based, inclusive; negative values do not count from the end and return `""`)

RET
- `string` -- String sliced to the specified range. An empty string if the range is empty or invalid

#### `mt.text.classify(text)`

Classifies the first Unicode code point of a text cluster into a character-category name convenient for animation.

ARGS
- `text` (`string`) Text cluster to classify

RET
- `string` -- One of `"kanji"`, `"hiragana"`, `"katakana"`, `"punctuation"`, `"latin"`, `"digit"`, `"space"`, or `"other"`

##### Notes

This is lightweight classification based on the first code point, not language detection across the entire grapheme cluster. Empty strings, emoji, combining marks, and anything else outside the defined ranges are classified as `"other"`.

### 20. Character and Part Selection

#### `mt.target.chars(ctx, specification, options?)`

Resolves a selection string to character numbers. The string uses the same grammar as the character and part target settings of the host, so a script can offer the same notation as an input.

- Tokens are separated by commas or whitespace.
- `c3` is character 3, `p2` is global part 2, and a bare number is a character in this function.
- `a-b` is an inclusive range. `c1-c3`, `p2-p5` and `2-4` are all valid. A bare end takes the kind of the other end, a reversed range is swapped, and a range whose ends have different kinds is ignored.
- A leading `!` excludes. An exclusion wins over every include, whatever the order.
- Numbers outside the text, malformed tokens and `0` are ignored.

A character is listed when at least one of its parts is selected, so `p5` lists the character that owns part 5.

ARGS
- `ctx` (`table`) `OnLayout` or `OnPath` context
- `specification` (`string`) Selection string
- `options` (`table` default `nil`) `{ empty = "none" | "all" }`. Applies when positive (non-`!`) tokens match no parts before exclusions are applied (e.g. `""`, `"!c2"`, or out-of-range/invalid tokens, but not `"c1 !c1"` when `c1` exists): `"none"` (default) selects nothing and `"all"` selects every character, with exclusions still applied

RET
- `integer[]` -- Ascending character numbers (the `ctx.chars` indices), ready for `ipairs`

```lua
function OnLayout(ctx)
    for _, characterNumber in ipairs(mt.target.chars(ctx, "1-3, 6, !c2")) do
        ctx.chars[characterNumber].scale = ctx.chars[characterNumber].scale * 1.2
    end
end
```

#### `mt.target.parts(ctx, specification, options?)`

Resolves a selection string to global part numbers. The grammar is the one described for `mt.target.chars`, except that a bare number is a part. A character selector such as `c3` selects all of that character's parts.

ARGS
- `ctx` (`table`) `OnLayout` or `OnPath` context
- `specification` (`string`) Selection string
- `options` (`table` default `nil`) `{ empty = "none" | "all" }`. Applies when positive (non-`!`) tokens match no parts before exclusions are applied (e.g. `""`, `"!p2"`, or out-of-range/invalid tokens, but not `"p1 !p1"` when `p1` exists): `"none"` (default) selects nothing and `"all"` selects every part, with exclusions still applied

RET
- `integer[]` -- Ascending global part numbers (the `ctx.parts` indices), ready for `ipairs`

```lua
function OnLayout(ctx)
    for _, partNumber in ipairs(mt.target.parts(ctx, "c1 p9")) do
        ctx.parts[partNumber].opacity = ctx.parts[partNumber].opacity * 0.5
    end
end
```

### 21. Clip Time

#### `mt.timeline.progress(ctx, fallbackDuration?)`

Gets the current progress from 0 to 1.

ARGS
- `ctx` (`table`) Context
- `fallbackDuration` (`number` seconds default `4.0`) Virtual clip length used for looping when the timeline is unavailable

RET
- `number` 0-1 -- Current progress

ERRORS

When the timeline is unavailable, specify a positive value for `fallbackDuration`.

#### `mt.timeline.duration(ctx, fallbackDuration?)`

Returns a positive host clip duration in seconds. When the host timeline is
unavailable, or its duration in seconds is not finite and positive, it returns
the requested fallback duration.

ARGS
- `ctx` (`table`) Context
- `fallbackDuration` (`number` seconds default `4.0`) Virtual clip length used when the timeline is unavailable

RET
- `number` seconds -- Host clip duration or fallback duration

ERRORS

An explicit `fallbackDuration` must be a finite positive number. When passed
a derived context returned by `window_ctx`, this function returns the duration
of that local time window.

#### `mt.timeline.remaining(ctx, fallbackDuration?)`

Returns the actual number of seconds remaining until the end of the clip. This is a basic building block for writing an outro (exit animation) in real time anchored to the endpoint, so its speed does not change with the clip length.

ARGS
- `ctx` (`table`) Context
- `fallbackDuration` (`number` seconds default `4.0`) Virtual clip length used for looping when the timeline is unavailable

RET
- `number` seconds -- Time remaining until the end of the clip

#### `mt.timeline.intro_outro_seconds(ctx, introSeconds, outroSeconds, fallbackDuration?)`

Returns progress for an intro anchored to the beginning of the clip and an outro anchored to the end, at a **fixed speed over the specified real number of seconds**. Changing the clip length does not change the transition speed. Only when the clip is shorter than `introSeconds + outroSeconds` are both intervals compressed proportionally to fit within the clip (automatic fast-forwarding).

ARGS
- `ctx` (`table`) Context
- `introSeconds` (`number` seconds) Intro length. Negative values are treated as `0`
- `outroSeconds` (`number` seconds) Outro length. Negative values are treated as `0`
- `fallbackDuration` (`number` seconds default `4.0`) Virtual clip length used when the timeline is unavailable

RET (multiple values)
1. `number` 0-1 -- `introProgress`. Intro progress
2. `number` 0-1 -- `outroProgress`. Outro progress

```lua
local intro, outro = mt.timeline.intro_outro_seconds(ctx, 0.8, 0.5)
character.offset_y = character.offset_y + (1.0 - mt.ease.out_cubic(intro)) * 0.2
character.scale = character.scale * (1.0 - mt.ease.in_cubic(outro))
```

#### `mt.timeline.window_progress(ctx, start, duration)`

Converts a time window in the supplied context to linear progress from 0 to 1.
It returns exactly `0.0` before `start` and exactly `1.0` at or after
`start + duration`. Within the window, it returns `(ctx.time - start) / duration`.

ARGS
- `ctx` (`table`) Context from which time is read
- `start` (`number` seconds) Start time within the context
- `duration` (`number` seconds) Length of the time window

RET
- `number` 0-1 -- Linear progress through the window, clamped before and after it

ERRORS

- `ctx.time` must be a number.
- `start` must be a finite number.
- `duration` must be a finite positive number.

```lua
local appear =
    mt.timeline.window_progress(ctx, 0.5, 0.8)
local disappear =
    mt.timeline.window_progress(ctx, 4.0, 0.5)

character.opacity = character.opacity * appear * (1.0 - disappear)
```

##### Notes

Use this when only progress is needed. Use `mt.timeline.window_ctx` when time and
frame must also be localized before passing the context to time-dependent APIs.

#### `mt.timeline.window_ctx(ctx, start, duration)`

Creates a derived ctx for a specified time window from the original ctx. `start` is the starting time in seconds within the original ctx, and `duration` is a positive window length.
The derived ctx's `time` is `ctx.time - start` clamped to `0-duration`; `frame`, `timeline.duration_*`, and `timeline.progress` are also converted to the same local time basis.
All other values, including canvas, Global, chars, and parts, are inherited from the original ctx.

ARGS
- `ctx` (`table`) Original context
- `start` (`number` seconds) Start time within the original context
- `duration` (`number` seconds) Length of the time window

RET
- `table` -- Derived context whose time-related values are remapped to the specified window

ERRORS

- `ctx.time` must be a number.
- `start` must be a finite number.
- `duration` must be a finite positive number.

```lua
local characterCtx =
    mt.timeline.window_ctx(ctx, (index - 1) * 0.08, 0.5)

local bounce = mt.bounce_y({ t = characterCtx.time })
local opacity = mt.ease.out_cubic(characterCtx.timeline.progress)
```

##### Notes

This API does not copy the original ctx or shared characters and parts. It is a shallow derived context that replaces only time-related values.

#### `mt.timeline.chain(ctx, initialValue, segments, options?)`

Evaluates pure functions for time intervals in sequence and passes the final return value of each completed interval to the next interval.
An `evaluate` before the current time is evaluated with that interval's end context, while only the current interval is evaluated with its interval-local `ctx`.
The return value may be any Lua value, including a number, color, or table combining coordinates and transforms.

ARGS
- `ctx` (`table`) Original context
- `initialValue` (Any) Initial value passed to the first interval
- `segments` (`table`) Array of animation or hold intervals
- `options` (`table` default `nil`) Settings used when the timeline is unavailable
- `options.fallback_duration` (`number` seconds default `4.0`) Virtual clip length

RET
- Any -- Value of the last interval evaluated through the current time

```lua
local result = mt.timeline.chain(ctx, initialValue, {
    {
        duration = 1.0,
        evaluate = function(segmentCtx, previousValue)
            return enterAnimation(segmentCtx, previousValue)
        end,
    },
    { hold = 0.5 },
    {
        duration = 1.2,
        evaluate = function(segmentCtx, previousValue)
            return bounceAnimation(segmentCtx, previousValue)
        end,
    },
})
```

##### Interval Context

`segmentCtx` inherits canvas, Global, chars, parts, and other values from the caller's `ctx`, replacing only time-related values with those of the current interval.
It can be passed like a normal `ctx` to APIs that read `ctx`, such as `mt.timeline.progress`.

- `segmentCtx.time` : `number` : seconds : Time since the interval began
- `segmentCtx.frame` : `number` : frame : Number of frames since the interval began
- `segmentCtx.fps` : `number` : fps : Same frame rate as the caller
- `segmentCtx.timeline.duration_seconds` : `number` : seconds : Logical duration of the interval
- `segmentCtx.timeline.duration_frames` : `number` : frame : Logical duration of the interval converted to frames
- `segmentCtx.timeline.progress` : `number` : 0-1 : Progress within the interval

##### Interval Forms

Each interval uses one of the following forms.

- Fixed-length animation : `{ duration = seconds, evaluate = function }` : Uses the return value of `evaluate(segmentCtx, previousValue)`
- Fixed-length hold : `{ hold = seconds }` : Retains the preceding value without calling a function
- Variable-length animation : `{ duration = "remaining", evaluate = function }` : Uses the remaining clip duration after fixed intervals are excluded
- Variable-length hold : `{ hold = "remaining" }` : Retains the preceding value for the remaining clip duration

`"remaining"` can be specified for only one interval within a chain. If a fixed-length outro follows it, only the variable interval absorbs changes in clip length, while the outro always completes at the end of the clip.

```lua
local state = mt.timeline.chain(ctx, initialState, {
    { duration = 1.0, evaluate = evaluateIntro },
    { duration = 1.2, evaluate = evaluateBounce },
    { duration = "remaining", evaluate = evaluateIdle },
    { duration = 0.6, evaluate = evaluateOutro },
}, {
    fallback_duration = 6.0,
})
```

If the total length of fixed intervals exceeds the clip length, all fixed intervals are compressed proportionally.
Because `segmentCtx.time` and `segmentCtx.timeline` are remapped to the declared duration, every animation reaches its ending state even in a short clip.
When the timeline is unavailable, `options.fallback_duration` (default `4.0` seconds) is used as a virtual looping clip length.

ERRORS

- `ctx.time` must be a number, and `segments` and `options` must be tables.
- Each interval must specify exactly one of `duration` or `hold`.
- A `duration` interval requires an `evaluate` function, which cannot be specified for a `hold` interval.
- An interval accepts only `duration`, `hold` and `evaluate`, and `options` only `fallback_duration`. The Simulator reports any other key at the call site.
- An interval length must be a finite number greater than or equal to 0, or `"remaining"`.
- Only one interval may specify `"remaining"`.
- `options.fallback_duration` must be a finite positive number.

> [!IMPORTANT]
> `evaluate` is reevaluated within the same frame to obtain the ending values of past intervals. Write it as a pure function that returns a value calculated from its arguments without directly modifying `ctx` or a character, and apply only the final result.
> Combine value-returning APIs such as `mt.bounce_y` with `segmentCtx.time`, rather than using APIs such as `mt.bounce_ground` that modify an item directly.

### 22. Masks

Immutable canvas opacity masks (`0..1`), applied via `ctx.masks:clip` / `ctx.masks:cutout`. Positions are Y-up canvas ratios; lengths/feather are in em (`1 em = 10%` canvas height = `1000` path units). See "Mask contract" for batching, limits, and emoji rules.

#### `mt.mask.from_path(path, options?) -> MtMask`

Accepts any `MtDrawingPath` (`mt.svg_path`, `mt.drawing_path`, `mt.rect_path`, `mt.circle_path`, `mt.ring_path`, `mt.sector_path`) and copies its current contour. Subsequent source edits do not change the mask.
Creation is allowed at top level and in all callbacks; the value can be retained across frames.
Coordinates use the same normalized 1000-units-per-em path convention as shapes. Placement follows shapes and is independent of the text's Global pose.

- `offset_x`, `offset_y` (default `0.5`) Normalized canvas placement, Y-up
- `pivot_x`, `pivot_y` (default `0.5`) Shape-style local pivot
- `scale`, `stretch_x`, `stretch_y` (default `1`) Signed scale and axis multipliers; zero is allowed
- `rotation` (default `0`) Clockwise 2D degrees
- `z`, `yaw`, `pitch` (default `0`) Shape-style 3D pose; only used with a camera
- `camera` (default `0`) `0` for flat placement, `"text"` for the text's camera, otherwise a camera declared through `ctx.cameras`

All numeric values must be finite Lua numbers; numeric strings are errors. Unknown keys are errors.
Every numeric option except `camera` is clamped to `-1000000..1000000` (same uniform bound as List of `ctx` Fields): finite values past it are clamped rather than raising an error. Zero and negative `scale`, `stretch_x` and `stretch_y` are kept.
A retained fixed-path definition uses the application frame's canvas and selected camera. An unavailable camera is an error when resolving the mask.

#### `mt.mask.from_elements(source, options?) -> MtMask`

Available in `OnLayout` and `OnPath`. `source` is a current character or shape reference, `ctx.chars`, `ctx.shapes`, or a dense list mixing both kinds.
A list forms the union of its contours; duplicate references count once. An empty list creates an empty mask; `nil` is an error.
The only option is boolean `include_stroke` (default `true`), which includes effective Stroke and Gap geometry; `false` uses fill geometry only.

The result records creation-time paths, transforms, style geometry, Write On, and deformation inputs independently of the source.
Contour calculation is deferred until after deformation. Later source edits, OnPath edits, masking, visibility changes, or a new frame do not update it.
To capture an edited path, create the mask after editing in `OnPath`.
Color emoji cannot be sources unless explicitly replaced with normal outline geometry.

#### `mt.mask.linear(options) -> MtMask`

Creates an opacity ramp across the whole canvas. The base line passes through `offset_x`/`offset_y` perpendicular to `angle`. Opacity is 0 before the base line, rises over `width` em in the `angle` direction, and is 1 beyond.

- `offset_x`, `offset_y` (default `0.5`) A point on the base line
- `angle` (default `0`) Direction of the ramp in degrees: `0` runs left to right, `90` top to bottom, clockwise positive (the same as `ctx.global.gradient.angle`)
- `width` (default `0`) Length of the ramp in em. A negative value is treated as `0`. `0` makes a one-pixel ramp
- `ease` (optional, none) Curve of the ramp (see below)
- `stops` (optional, none) Opacity along the ramp (see below)

`options` is a required table. Every numeric option is clamped to `-1000000..1000000` (same uniform bound as List of `ctx` Fields), except that `width` starts at `0`: finite values outside the range are clamped rather than raising an error, so it is safe for a value to pass through negative during an animation. Non-finite numbers or non-numbers raise an error. The mask is flat on the canvas: `z`, `yaw`, `pitch`, `camera`, `rotation` and `scale` are unknown keys.

#### `mt.mask.radial(options) -> MtMask`

Creates a circular opacity ramp. Opacity is 1 within `inner_radius`, falls toward `outer_radius`, and is 0 beyond. The shape stays circular on any canvas aspect ratio.

- `offset_x`, `offset_y` (default `0.5`) Center
- `inner_radius` (default `0`) Radius in em up to which opacity stays at the start. A negative value is treated as `0`, and a value above `outer_radius` as `outer_radius`
- `outer_radius` Radius in em beyond which opacity stays at the end. A negative value is treated as `0`. Above `0`, radii closer than one pixel make a one-pixel ramp
- `ease` (optional, none) Curve of the ramp (see below)
- `stops` (optional, none) Opacity along the ramp (see below)

The number options are held to their ranges as for `mt.mask.linear`, with `inner_radius` and `outer_radius` starting at `0`; `inner_radius` is then held to at most `outer_radius`.

When `outer_radius` is `0`, no ramp is left at the center: the whole canvas takes the opacity beyond `outer_radius` (0 by default, 1 if `stops` ends at 1).

##### Ramp curves: `ease` and `stops`

Both describe opacity by position along the ramp, `t`, which is 0 at the base line or `inner_radius` and 1 at `width` or `outer_radius`. They do not change over time: a mask is fixed when it is created. To move or change a mask, create a new one each frame with new options.

- `ease`: an `mt.ease` name such as `"out_cubic"`, or a function `function(t) return ... end`. It only shapes the change between the ends; the ends stay the same: a linear mask goes from 0 to 1, a radial mask from 1 at `inner_radius` to 0 at `outer_radius`.
- `stops`: keys in the `mt.keyframes` format, `{ { t = 0, v = 0 }, { t = 0.5, v = 1, ease = "out_cubic" }, ... }`. `t` is a position, not a time, and `v` is the opacity shown there, for radial masks too (no inversion). Before the first key and after the last, the nearest key's `v` continues to the edge of the canvas.
- `ease` and `stops` cannot be given together. The curve is evaluated once at creation at 65 evenly spaced points, clamped to 0..1, and interpolated linearly between them. A function is not called again later.

```lua
-- Fade the text in from the left over one em, moving the edge across the canvas.
function OnLayout(ctx)
  local edge = mt.mask.linear({ offset_x = ctx.time * 0.5, width = 1, ease = "in_out_sine" })
  ctx.masks:clip(ctx.chars, edge)
end
```

#### `mask:feather(amount_x, amount_y?) -> MtMask`

Returns a new mask whose opacity is spread by a Gaussian blur. `amount_x` and `amount_y` are the Gaussian sigma in em, from 0 to 10; a negative value is treated as 0 and a value above 10 as 10. It has the same definition as `blur.amount_x` and `blur.amount_y`; `amount_y` defaults to `amount_x`. `feather(0)` keeps the mask unchanged.
The blur is applied on the canvas after the mask is placed and projected, so its width stays constant across a 3D-projected source. Any mask can be feathered, including combined and already feathered masks.

#### `mask:intersect(otherMask)` / `mask:union(otherMask)` / `mask:subtract(otherMask)`

Return a new `MtMask` without changing either operand. For opacities `a` and `b`, intersection gives `a * b`, union `a + b - a * b`, and subtraction `a * (1 - b)`.
Both operands must already be masks; convert paths or elements explicitly. Masks made only from contours are combined as contours before antialiasing, so shared edges are not antialiased twice. When an operand contains a linear, radial or feathered mask, the opacities are combined per pixel, and contour-only parts of the expression are still combined as contours first.
An expression containing such masks may nest up to 64 levels and hold up to 1024 terms, counting a mask once for each use; contour-only expressions have no such limit.
