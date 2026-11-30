local PLOT_X_MIN = 0.04
local PLOT_X_MAX = 0.96
local PLOT_Y_MIN = 0.08
local PLOT_Y_MAX = 0.92
local HANDLE_RADIUS = 0.072
local DISPLAY_FREQ_MIN_HZ = 10.0
local DISPLAY_FREQ_MAX_HZ = 22000.0
local DISPLAY_FREQ_LOG_SPAN = math.log(DISPLAY_FREQ_MAX_HZ / DISPLAY_FREQ_MIN_HZ)
local FREQUENCY_AXIS_ANCHORS = {
  { hz = 100, label = "100 Hz", priority = 1 },
  { hz = 1000, label = "1 kHz", priority = 0 },
  { hz = 10000, label = "10 kHz", priority = 1 }
}

local FILTER_TYPE_RAIL = {
  label = "Type",
  idle_label = "Select a band · Type",
  options = {
    {
      id = "hp1",
      label = "High pass · 1st order",
      match = "High pass (1st)",
      glyph = "high_pass_1st",
      order_badge = "1"
    },
    {
      id = "hp2",
      label = "High pass · 2nd order",
      match = "High pass (2nd)",
      glyph = "high_pass_2nd",
      order_badge = "2"
    },
    {
      id = "ls",
      label = "Low shelf",
      match = "Low shelf",
      glyph = "low_shelf"
    },
    {
      id = "pk",
      label = "Peak",
      match = "Peak",
      glyph = "peak"
    },
    {
      id = "hs",
      label = "High shelf",
      match = "High shelf",
      glyph = "high_shelf"
    },
    {
      id = "lp1",
      label = "Low pass · 1st order",
      match = "Low pass (1st)",
      glyph = "low_pass_1st",
      order_badge = "1"
    },
    {
      id = "lp2",
      label = "Low pass · 2nd order",
      match = "Low pass (2nd)",
      glyph = "low_pass_2nd",
      order_badge = "2"
    }
  }
}

local function format_width_text(parameter)
  if parameter == nil then return "Unavailable" end
  local v = parameter.value
  if v == 1 then return "Mono" end
  if v == 2 then return "Stereo" end
  if v > 2 then return tostring(v) .. " ch" end
  return tostring(v) .. " (invalid)"
end

local function io_bus(parameter)
  if parameter == nil then return nil end
  if parameter.is_input or parameter.is_output then return parameter end
  return nil
end

local function io_output_mode(parameter)
  if parameter == nil then return nil end
  if parameter.is_output_mode then return parameter end
  return nil
end

local function parameter_text(parameter)
  if parameter == nil then return "Unavailable" end
  local enum = parameter.enum_values[parameter.value + 1]
  if enum ~= nil and enum ~= "" then return enum end
  if parameter.display_value ~= "" then return parameter.display_value end
  return tostring(parameter.value)
end

local function normalized_parameter_value(parameter, value)
  if parameter == nil or parameter.maximum == parameter.minimum then return 0 end
  return math.max(
    0,
    math.min(
      1,
      (value - parameter.minimum) /
        (parameter.maximum - parameter.minimum)
    )
  )
end

local function normalized_value(parameter)
  if parameter == nil then return 0 end
  return normalized_parameter_value(parameter, parameter.value)
end

local function engineering_value(parameter)
  if parameter == nil then return 0 end
  return parameter.value * (10 ^ parameter.power_of_ten)
end

local function supports_gain(filter_type)
  return filter_type == 4 or filter_type == 5 or filter_type == 6
end

local function supports_q(filter_type)
  return filter_type == 2 or filter_type == 3 or filter_type == 6
end

local function is_writable(parameter)
  return parameter ~= nil and
    not parameter.disabled and
    parameter.io_flags == 0 and
    parameter.maximum > parameter.minimum
end

local function band_parameter(channel, band, name)
  return nt.parameter(channel .. ":" .. band .. ":" .. name)
end

local function configured_band_limit()
  if type(algorithm.specifications) == "table" then
    local spec_bands = algorithm.specifications[2]
    if type(spec_bands) == "number" and spec_bands >= 1 then
      return math.floor(spec_bands)
    end
  end
  return nil
end

local function discover_bands(channel)
  local limit = configured_band_limit()
  local discovered = {}
  for _, parameter in ipairs(algorithm.parameters) do
    local first_separator = string.find(parameter.name, ":")
    if first_separator ~= nil then
      local found_channel =
        tonumber(string.sub(parameter.name, 1, first_separator - 1))
      local remainder = string.sub(parameter.name, first_separator + 1)
      local second_separator = string.find(remainder, ":")
      if found_channel == channel and second_separator ~= nil and
          string.sub(remainder, second_separator + 1) == "Enable" then
        local found_band =
          tonumber(string.sub(remainder, 1, second_separator - 1))
        if found_band ~= nil and found_band >= 1 and
            (limit == nil or found_band <= limit) then
          discovered[found_band] = true
        end
      end
    end
  end

  local bands = {}
  for band, _ in pairs(discovered) do table.insert(bands, band) end
  table.sort(bands)
  return bands
end

-- Shared plot axis projections (normalized frequency sweep -> plot X,
-- settings-derived dB -> plot Y). Handles stay clamped to the plot.
local function plot_x_for_position(position)
  return PLOT_X_MIN +
    math.max(0, math.min(1, position)) * (PLOT_X_MAX - PLOT_X_MIN)
end

local function plot_y_for_db(db)
  return math.max(PLOT_Y_MIN, math.min(PLOT_Y_MAX, 0.5 - db / 36))
end

local function curve_y_for_db(db)
  return 0.5 - db / 36
end

-- Display-model inverse mapping from anchor Hz into the Frequency parameter's
-- raw domain (10 Hz..22 kHz log display coordinates, not rate calibration).
local function frequency_raw_for_display_hz(parameter, hz)
  if parameter == nil or parameter.maximum <= parameter.minimum then
    return nil
  end
  local clamped_hz =
    math.max(DISPLAY_FREQ_MIN_HZ, math.min(DISPLAY_FREQ_MAX_HZ, hz))
  local ratio =
    math.log(clamped_hz / DISPLAY_FREQ_MIN_HZ) / DISPLAY_FREQ_LOG_SPAN
  return parameter.minimum + ratio * (parameter.maximum - parameter.minimum)
end

local function channel_frequency_parameter(bands)
  for _, band in ipairs(bands) do
    if band.frequency ~= nil and
        band.frequency.maximum > band.frequency.minimum then
      return band.frequency
    end
  end
  return nil
end

local function format_signed_db_label(db)
  local rounded = math.floor(db + 0.5)
  if math.abs(db - rounded) < 0.000001 then
    if rounded > 0 then
      return "+" .. tostring(rounded) .. " dB"
    end
    return tostring(rounded) .. " dB"
  end
  if db > 0 then
    return string.format("+%.1f dB", db)
  end
  return string.format("%.1f dB", db)
end

local function channel_gain_tick_bounds(bands)
  local min_db = nil
  local max_db = nil
  for _, band in ipairs(bands) do
    local scale = 10 ^ band.gain.power_of_ten
    local band_min = band.gain.minimum * scale
    local band_max = band.gain.maximum * scale
    if band_min < band_max then
      if min_db == nil or band_min < min_db then min_db = band_min end
      if max_db == nil or band_max > max_db then max_db = band_max end
    end
  end
  if min_db == nil or max_db == nil then
    return -12, 12
  end
  local unclamped_limit = (0.5 - PLOT_Y_MIN) * 36 - 0.12
  return math.max(-unclamped_limit, min_db), math.min(unclamped_limit, max_db)
end

-- Composite and individual active band EQ curve calculation (kept isolated
-- from handle placement, hit-testing, gestures, and parameter writes).
-- Delegates float32 biquad evaluation to the narrowly scoped bundled-EQ Dart
-- helper at the explicit 48 kHz internal reference rate over the 64-point log
-- sweep and passes compact flat dB arrays to ui.polyline to avoid per-point
-- Lua table allocation during continuous drag frames.
local function calculate_curves(bands)
  if _nt_eqpa_curve_db == nil then return nil, {} end

  local descriptors = {}
  for _, band in ipairs(bands) do
    local enabled = band.enabled.value ~= 0
    local descriptor = {
      enabled = enabled,
      filter_type = band.filter_type.value,
      frequency_raw = band.frequency.value,
      frequency_min = band.frequency.minimum,
      frequency_max = band.frequency.maximum,
      q_raw = band.q.value,
      q_min = band.q.minimum,
      q_max = band.q.maximum,
      gain_db = engineering_value(band.gain)
    }
    table.insert(descriptors, descriptor)
  end

  if _nt_eqpa_curves_db ~= nil then
    local evaluation = _nt_eqpa_curves_db(descriptors)
    if evaluation == nil then return nil, {} end
    local composite = evaluation.composite
    if composite == nil or #composite < 2 then return nil, {} end
    local band_traces = {}
    if type(evaluation.bands) == "table" then
      for index, band in ipairs(bands) do
        if band.enabled.value ~= 0 then
          local curve_db = evaluation.bands[index]
          if curve_db ~= nil and #curve_db >= 2 then
            table.insert(band_traces, {
              band_number = band.number,
              values = curve_db
            })
          end
        end
      end
    end
    return composite, band_traces
  end

  local curve_db = _nt_eqpa_curve_db(descriptors)
  if curve_db == nil or #curve_db < 2 then return nil, {} end
  return curve_db, {}
end

local function response_shapes(samples, band_traces)
  if samples == nil then return {} end
  local shapes = {}
  if band_traces ~= nil then
    for _, trace in ipairs(band_traces) do
      local color_slot = ((trace.band_number - 1) % 4) + 1
      table.insert(shapes, ui.polyline {
        values = trace.values,
        x_from = PLOT_X_MIN,
        x_to = PLOT_X_MAX,
        y_origin = 0.5,
        y_divisor = 36,
        stroke = "plot_band_" .. tostring(color_slot),
        stroke_width = 1.2
      })
    end
  end
  table.insert(shapes, ui.polyline {
    values = samples,
    x_from = PLOT_X_MIN,
    x_to = PLOT_X_MAX,
    y_origin = 0.5,
    y_divisor = 36,
    stroke = "plot_trace",
    stroke_width = 2.2,
    fill = "plot_fill",
    fill_baseline_y = plot_y_for_db(0)
  })
  return shapes
end

-- Axes reuse the exact plot_x_for_position and plot_y_for_db projections.
-- Horizontal ticks project the 100 Hz / 1 kHz / 10 kHz display-model anchors
-- through the channel's Frequency descriptor and plot_x_for_position; vertical
-- ticks reflect the channel's live Gain dB domain within plot_y_for_db's
-- unclamped span.
local function plot_frame_for_channel(bands)
  local min_db, max_db = channel_gain_tick_bounds(bands)
  local y_ticks = {}
  if max_db > 0 then
    table.insert(y_ticks, {
      position = plot_y_for_db(max_db),
      label = format_signed_db_label(max_db),
      priority = 0
    })
  end
  table.insert(y_ticks, {
    position = plot_y_for_db(0),
    label = "0 dB",
    priority = 0,
    emphasized = true
  })
  if min_db < 0 then
    table.insert(y_ticks, {
      position = plot_y_for_db(min_db),
      label = format_signed_db_label(min_db),
      priority = 0
    })
  end

  local x_ticks = {}
  local frequency = channel_frequency_parameter(bands)
  if frequency ~= nil then
    for _, anchor in ipairs(FREQUENCY_AXIS_ANCHORS) do
      local raw = frequency_raw_for_display_hz(frequency, anchor.hz)
      if raw ~= nil then
        table.insert(x_ticks, {
          position = plot_x_for_position(
            normalized_parameter_value(frequency, raw)
          ),
          label = anchor.label,
          priority = anchor.priority
        })
      end
    end
  end

  return {
    style = "scientific",
    x_tick_mode = "centered_grouped",
    x_ticks = x_ticks,
    y_ticks = y_ticks
  }
end

local function gain_axis_bounds(gain_parameter)
  local scale = 10 ^ gain_parameter.power_of_ten
  local min_db = gain_parameter.minimum * scale
  local max_db = gain_parameter.maximum * scale
  local from = plot_y_for_db(max_db)
  local to = plot_y_for_db(min_db)
  if from < to then
    return from, to
  end
  return PLOT_Y_MIN, PLOT_Y_MAX
end

local function band_id(channel, number)
  return "eq-ch" .. channel .. "-band" .. number
end

local function band_label(channel, number)
  return "Channel " .. channel .. " · Band " .. number
end

-- Per-band handle targets positioned strictly from individual band settings
-- and plot axes, completely independent of curve sampling.
local function band_targets(channel, bands)
  local targets = {}
  for _, band in ipairs(bands) do
    if band.enabled.value ~= 0 then
      local filter_type = band.filter_type.value
      local handle_x = plot_x_for_position(normalized_value(band.frequency))
      local handle_y = supports_gain(filter_type) and
        plot_y_for_db(engineering_value(band.gain)) or 0.5

      local target = {
        id = band_id(channel, band.number),
        label = band_label(channel, band.number),
        badge = tostring(band.number),
        detail_parameter = band.filter_type.number,
        frequency_readout = {
          parameter = band.frequency.number,
          minimum_hz = DISPLAY_FREQ_MIN_HZ,
          maximum_hz = DISPLAY_FREQ_MAX_HZ
        },
        parametric_eq_q_readout_parameter =
          supports_q(filter_type) and band.q.number or nil,
        choice_parameter = band.filter_type.number,
        guard_parameters = {
          band.enabled.number,
          band.filter_type.number
        },
        shape = "circle",
        x = handle_x,
        y = handle_y,
        radius = HANDLE_RADIUS,
        selectable = true,
        order = band.number,
        enabled = true
      }

      if is_writable(band.frequency) then
        target.x_axis = {
          parameter = band.frequency.number,
          from = PLOT_X_MIN,
          to = PLOT_X_MAX,
          step = 1,
          invert = false
        }
      end

      if supports_gain(filter_type) and is_writable(band.gain) then
        local gain_from, gain_to = gain_axis_bounds(band.gain)
        target.y_axis = {
          parameter = band.gain.number,
          from = gain_from,
          to = gain_to,
          step = 1,
          invert = true
        }
      end

      if supports_q(filter_type) and is_writable(band.q) then
        target.shift_y_axis = {
          parameter = band.q.number,
          from = PLOT_Y_MIN,
          to = PLOT_Y_MAX,
          step = 1,
          invert = true
        }
        target.wheel = {
          parameter = band.q.number,
          step = 1,
          invert = false,
          accept_pan_zoom = true
        }
      end

      if supports_q(filter_type) and band.q.io_flags == 0 then
        target.selection_slider = {
          parameter = band.q.number,
          step = 1,
          enabled = is_writable(band.q)
        }
      end

      table.insert(targets, target)
    end
  end
  return targets
end

local function idle_readout_text(channel, bands, samples)
  local enabled_count = 0
  for _, band in ipairs(bands) do
    if band.enabled.value ~= 0 then
      enabled_count = enabled_count + 1
    end
  end
  local status = samples == nil and " · EQ response unavailable" or ""
  if enabled_count == 0 then
    return "Channel " .. channel .. " · All bands disabled" .. status
  end
  return "Channel " .. channel .. " · Select or drag a numbered band" .. status
end

local function response_description(channel, bands, samples)
  local descriptions = {}
  for _, band in ipairs(bands) do
    if band.enabled.value ~= 0 then
      local text = "band " .. band.number .. " " ..
        parameter_text(band.filter_type) .. " at " ..
        parameter_text(band.frequency)
      if supports_gain(band.filter_type.value) then
        text = text .. ", gain " .. parameter_text(band.gain)
      end
      if supports_q(band.filter_type.value) then
        text = text .. ", Q —"
      end
      table.insert(descriptions, text)
    end
  end

  local min_db, max_db = channel_gain_tick_bounds(bands)
  local scale_summary =
    "Horizontal scale marks 100 Hz, 1 kHz, and 10 kHz across the display frequency sweep; " ..
    "vertical scale spans " .. format_signed_db_label(min_db) .. " to " ..
    format_signed_db_label(max_db) .. " around 0 dB."

  if samples == nil then
    return "EQ response unavailable for channel " .. channel .. ". " ..
      scale_summary .. " Numbered handles show individual band settings."
  end
  if #descriptions == 0 then
    return "Flat EQ response preview for channel " .. channel ..
      " because every band is disabled. " .. scale_summary
  end
  return "Calculated EQ response preview for channel " .. channel .. ": " ..
    table.concat(descriptions, "; ") .. ". " .. scale_summary ..
    " Numbered handles show individual band settings."
end

local channel_sections = {}

for _, channel in ipairs(nt.channels()) do
  local width = nt.channel_parameter(channel, "Width")
  local input_bus = io_bus(nt.channel_parameter(channel, "Input"))
  local output_bus = io_bus(nt.channel_parameter(channel, "Output"))
  local output_mode = io_output_mode(nt.channel_parameter(channel, "Output mode"))
  local band_numbers = discover_bands(channel)
  local bands = {}

  for _, band_number in ipairs(band_numbers) do
    local enabled = band_parameter(channel, band_number, "Enable")
    local filter_type = band_parameter(channel, band_number, "Type")
    local frequency = band_parameter(channel, band_number, "Frequency")
    local q = band_parameter(channel, band_number, "Q")
    local gain = band_parameter(channel, band_number, "Gain")
    if enabled ~= nil and filter_type ~= nil and frequency ~= nil and
        q ~= nil and gain ~= nil then
      table.insert(bands, {
        number = band_number,
        enabled = enabled,
        filter_type = filter_type,
        frequency = frequency,
        q = q,
        gain = gain
      })
    end
  end

  if width ~= nil and #bands > 0 then
    local enable_toggles = {}
    for _, band in ipairs(bands) do
      if band.enabled.io_flags == 0 then
        enable_toggles[band.number] = ui.toggle {
          label = "Enabled",
          parameter = band.enabled.number,
          enabled = not band.enabled.disabled and
            band.enabled.minimum == 0 and band.enabled.maximum == 1
        }
      end
    end

    local plot_toggles = {}
    for _, band in ipairs(bands) do
      table.insert(plot_toggles, {
        target_id = band_id(channel, band.number),
        badge = tostring(band.number),
        label = band_label(channel, band.number) .. " Enable",
        toggle = enable_toggles[band.number]
      })
    end

    local routing_children = {}
    if input_bus ~= nil then
      table.insert(routing_children, ui.routing_field {
        label = "Input",
        parameter = input_bus.number,
        width_parameter = width.number
      })
    end
    if output_bus ~= nil then
      table.insert(routing_children, ui.routing_field {
        label = "Output",
        parameter = output_bus.number,
        width_parameter = width.number,
        mode_parameter = output_mode ~= nil and output_mode.number or nil,
        in_place_when_none = true
      })
    end

    local bus_controls = ui.slider {
      label = "Bus width",
      parameter = width.number
    }
    if #routing_children > 0 then
      bus_controls = ui.column {
        gap = 8,
        padding = 0,
        children = {
          bus_controls,
          ui.row {
            gap = 16,
            children = routing_children
          }
        }
      }
    end

    local samples, band_traces = calculate_curves(bands)
    local children = {
      ui.canvas {
        semantics_label = response_description(channel, bands, samples),
        aspect_ratio = 3.0,
        drag_threshold = 4,
        cycle_overlapping_selection = true,
        dim_other_targets_on_drag = true,
        preserve_grab_offset = true,
        enable_shift_y_drag = true,
        show_readout = true,
        readout_top_spacing = 16,
        idle_readout = idle_readout_text(channel, bands, samples),
        choice_rail = FILTER_TYPE_RAIL,
        selection_slider = {
          label = "Q",
          idle_hint = "Select band",
          unavailable_label = "N/A"
        },
        plot_frame = plot_frame_for_channel(bands),
        plot_toggles = plot_toggles,
        shapes = response_shapes(samples, band_traces),
        targets = band_targets(channel, bands)
      },
      bus_controls
    }

    for _, band in ipairs(bands) do
      local band_children = {}
      if enable_toggles[band.number] ~= nil then
        table.insert(band_children, enable_toggles[band.number])
      end
      table.insert(band_children, ui.choice {
        label = "Type",
        parameter = band.filter_type.number
      })
      table.insert(band_children, ui.slider {
        label = "Frequency",
        parameter = band.frequency.number
      })
      if supports_q(band.filter_type.value) then
        table.insert(band_children, ui.slider {
          label = "Q",
          parameter = band.q.number
        })
      end
      if supports_gain(band.filter_type.value) then
        table.insert(band_children, ui.slider {
          label = "Gain",
          parameter = band.gain.number
        })
      end

      local subtitle = parameter_text(band.filter_type) .. " · " ..
        parameter_text(band.frequency)
      if supports_gain(band.filter_type.value) then
        subtitle = subtitle .. " · " .. parameter_text(band.gain)
      end
      table.insert(children, ui.section {
        title = "Band " .. band.number,
        subtitle = subtitle,
        children = band_children
      })
    end

    table.insert(channel_sections, ui.section {
      title = "Channel " .. channel,
      subtitle = #bands .. " bands · width " .. format_width_text(width),
      initially_expanded = #channel_sections == 0,
      children = children
    })
  end
end

if #channel_sections == 0 then
  table.insert(channel_sections, ui.text {
    text = "No parametric EQ channels were found in this slot.",
    style = "body"
  })
end

return {
  version = 1,
  title = "EQ Parametric",
  root = ui.column {
    gap = 16,
    padding = 16,
    children = channel_sections
  }
}
