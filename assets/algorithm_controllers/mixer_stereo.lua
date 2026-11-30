local function display_value(parameter)
  if parameter == nil then return "" end
  if parameter.display_value ~= nil and parameter.display_value ~= "" then
    return parameter.display_value
  end
  local enum = parameter.enum_values[parameter.value + 1]
  if enum ~= nil and enum ~= "" then return enum end

  local value = parameter.value
  local decimals = 0
  if parameter.power_of_ten ~= nil and parameter.power_of_ten < 0 then
    decimals = -parameter.power_of_ten
    value = value * (10 ^ parameter.power_of_ten)
  end
  local text = decimals > 0 and
    string.format("%." .. decimals .. "f", value) or tostring(value)
  if parameter.unit ~= nil and parameter.unit ~= "" then
    return text .. " " .. parameter.unit
  end
  return text
end

local function non_io(parameter)
  if parameter == nil then return nil end
  if parameter.io_flags ~= nil and parameter.io_flags ~= 0 then return nil end
  return parameter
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

local function is_writable_pan(parameter)
  local p = non_io(parameter)
  if p == nil then return false end
  if p.disabled then return false end
  if p.minimum == nil or p.maximum == nil or p.minimum >= p.maximum then
    return false
  end
  return true
end

local function is_space_byte(b)
  return b == 32 or b == 9 or b == 10 or b == 13
end

local function trim(text)
  if type(text) ~= "string" then return "" end
  local len = string.len(text)
  local start_idx = 1
  while start_idx <= len and is_space_byte(string.byte(text, start_idx)) do
    start_idx = start_idx + 1
  end
  local end_idx = len
  while end_idx >= start_idx and is_space_byte(string.byte(text, end_idx)) do
    end_idx = end_idx - 1
  end
  if start_idx > end_idx then return "" end
  return string.sub(text, start_idx, end_idx)
end

local function parse_positive_int(digits, max_value)
  if type(digits) ~= "string" then return nil end
  local len = string.len(digits)
  if len == 0 then return nil end
  local first = string.byte(digits, 1)
  if first < 49 or first > 57 then return nil end
  local value = first - 48
  for i = 2, len do
    local b = string.byte(digits, i)
    if b < 48 or b > 57 then return nil end
    value = value * 10 + (b - 48)
    if value > max_value then return nil end
  end
  if value < 1 or value > max_value then return nil end
  return value
end

local function parse_channel_page_number(page_name)
  if type(page_name) ~= "string" then return nil end
  local trimmed = trim(page_name)
  if string.len(trimmed) < 9 then return nil end
  if string.lower(string.sub(trimmed, 1, 8)) ~= "channel " then
    return nil
  end
  return parse_positive_int(string.sub(trimmed, 9), 32)
end

-- Classify a parameter's role within an authoritative Channel N page using the
-- verified firmware suffix after the final colon separator(s), independent of
-- the channel's alias prefix (including colons, spaces, or punctuation).
local function classify_page_role(param_name)
  if type(param_name) ~= "string" or param_name == "" then
    return nil, nil
  end
  local last_colon = nil
  local second_last_colon = nil
  local pos = 1
  while true do
    local found = string.find(param_name, ":", pos, true)
    if found == nil then break end
    second_last_colon = last_colon
    last_colon = found
    pos = found + 1
  end
  if last_colon == nil or last_colon <= 1 then
    return nil, nil
  end
  local tail = string.lower(trim(string.sub(param_name, last_colon + 1)))
  if tail == "input left/mono" or tail == "left input" or tail == "input left" or tail == "input" then
    return "input_left", nil
  end
  if tail == "input right" or tail == "right input" then
    return "input_right", nil
  end
  if tail == "gain" then return "gain", nil end
  if tail == "pan" then return "pan", nil end
  if tail == "mute" then return "mute", nil end
  if tail == "solo" then return "solo", nil end
  if tail == "name" then return "name", nil end
  if tail == "send gain" then
    if second_last_colon == nil or second_last_colon <= 1 then
      return nil, nil
    end
    local send_digits = trim(
      string.sub(param_name, second_last_colon + 1, last_colon - 1)
    )
    local send_num = parse_positive_int(send_digits, 6)
    if send_num ~= nil then
      return "send_gain", send_num
    end
  end
  return nil, nil
end

-- Strict canonical numeric role classifier used only when pages are absent.
-- Never guesses custom labels or colon-bearing prefixes.
local function classify_pageless_canonical_role(param_name)
  if type(param_name) ~= "string" or param_name == "" then
    return nil, nil, nil
  end
  local first_colon = string.find(param_name, ":", 1, true)
  if first_colon == nil or first_colon <= 1 then
    return nil, nil, nil
  end
  local channel = parse_positive_int(string.sub(param_name, 1, first_colon - 1), 32)
  if channel == nil then
    return nil, nil, nil
  end
  local rest = string.sub(param_name, first_colon + 1)
  local lowered = string.lower(trim(rest))
  if lowered == "input left/mono" or lowered == "left input" or lowered == "input left" or lowered == "input" then
    return channel, "input_left", nil
  end
  if lowered == "input right" or lowered == "right input" then
    return channel, "input_right", nil
  end
  if lowered == "gain" then return channel, "gain", nil end
  if lowered == "pan" then return channel, "pan", nil end
  if lowered == "mute" then return channel, "mute", nil end
  if lowered == "solo" then return channel, "solo", nil end
  if lowered == "name" then return channel, "name", nil end
  local second_colon = string.find(rest, ":", 1, true)
  if second_colon ~= nil and second_colon > 1 then
    local send_digits = trim(string.sub(rest, 1, second_colon - 1))
    local send_tail = string.lower(trim(string.sub(rest, second_colon + 1)))
    if send_tail == "send gain" then
      local send_num = parse_positive_int(send_digits, 6)
      if send_num ~= nil then
        return channel, "send_gain", send_num
      end
    end
  end
  return nil, nil, nil
end

local function new_role_bucket()
  return {
    roles = { sends = {} },
    ambiguous = { sends = {} }
  }
end

local function record_role(bucket, role, send_num, param)
  local is_bindable = (role == "input_left" or role == "input_right") and
    (io_bus(param) ~= nil) or (non_io(param) ~= nil)
  if role == "send_gain" then
    if bucket.ambiguous.sends[send_num] then return end
    if bucket.roles.sends[send_num] ~= nil then
      bucket.roles.sends[send_num] = nil
      bucket.ambiguous.sends[send_num] = true
    elseif is_bindable then
      bucket.roles.sends[send_num] = param
    else
      bucket.ambiguous.sends[send_num] = true
    end
  else
    if bucket.ambiguous[role] then return end
    if bucket.roles[role] ~= nil then
      bucket.roles[role] = nil
      bucket.ambiguous[role] = true
    elseif is_bindable then
      bucket.roles[role] = param
    else
      bucket.ambiguous[role] = true
    end
  end
end

local function bucket_has_controls(roles)
  if roles.gain ~= nil or roles.pan ~= nil or roles.mute ~= nil or roles.solo ~= nil then
    return true
  end
  for send = 1, 6 do
    if roles.sends[send] ~= nil then return true end
  end
  return false
end

-- Index parameters by actual hardware parameter number (never list offset),
-- rejecting duplicated parameter numbers as ambiguous.
local params_by_number = {}
local duplicate_param_numbers = {}
if type(algorithm.parameters) == "table" then
  for _, parameter in ipairs(algorithm.parameters) do
    if type(parameter) == "table" and type(parameter.number) == "number" then
      local num = parameter.number
      if duplicate_param_numbers[num] then
        params_by_number[num] = nil
      elseif params_by_number[num] ~= nil then
        params_by_number[num] = nil
        duplicate_param_numbers[num] = true
      else
        params_by_number[num] = parameter
      end
    end
  end
end

local channels = {}
local channel_roles = {}
local has_pages = type(algorithm.pages) == "table" and #algorithm.pages > 0

if has_pages then
  local channel_pages = {}
  local ambiguous_channel_pages = {}
  local param_channel_page_count = {}

  for _, page in ipairs(algorithm.pages) do
    if type(page) == "table" then
      local ch = parse_channel_page_number(page.name)
      if ch ~= nil then
        if channel_pages[ch] ~= nil or ambiguous_channel_pages[ch] then
          channel_pages[ch] = nil
          ambiguous_channel_pages[ch] = true
        else
          channel_pages[ch] = page
        end
        if type(page.parameters) == "table" then
          local seen_in_page = {}
          for _, param_num in ipairs(page.parameters) do
            if type(param_num) == "number" and not seen_in_page[param_num] then
              seen_in_page[param_num] = true
              param_channel_page_count[param_num] =
                (param_channel_page_count[param_num] or 0) + 1
            end
          end
        end
      end
    end
  end

  local candidate_channels = {}
  for ch, _ in pairs(channel_pages) do
    table.insert(candidate_channels, ch)
  end
  table.sort(candidate_channels)

  for _, ch in ipairs(candidate_channels) do
    local page = channel_pages[ch]
    local bucket = new_role_bucket()
    if type(page.parameters) == "table" then
      local seen_in_page = {}
      for _, param_num in ipairs(page.parameters) do
        if type(param_num) == "number" and
            not seen_in_page[param_num] and
            param_channel_page_count[param_num] == 1 then
          seen_in_page[param_num] = true
          local param = params_by_number[param_num]
          if param ~= nil then
            local role, send_num = classify_page_role(param.name)
            if role ~= nil then
              record_role(bucket, role, send_num, param)
            end
          end
        end
      end
    end
    if bucket_has_controls(bucket.roles) then
      table.insert(channels, ch)
      channel_roles[ch] = bucket.roles
    end
  end
else
  local buckets = {}
  if type(algorithm.parameters) == "table" then
    for _, parameter in ipairs(algorithm.parameters) do
      if type(parameter) == "table" and
          type(parameter.number) == "number" and
          params_by_number[parameter.number] == parameter then
        local ch, role, send_num =
          classify_pageless_canonical_role(parameter.name)
        if ch ~= nil and role ~= nil then
          local bucket = buckets[ch]
          if bucket == nil then
            bucket = new_role_bucket()
            buckets[ch] = bucket
          end
          record_role(bucket, role, send_num, parameter)
        end
      end
    end
  end

  local candidate_channels = {}
  for ch, _ in pairs(buckets) do
    table.insert(candidate_channels, ch)
  end
  table.sort(candidate_channels)

  for _, ch in ipairs(candidate_channels) do
    local roles = buckets[ch].roles
    if bucket_has_controls(roles) then
      table.insert(channels, ch)
      channel_roles[ch] = roles
    end
  end
end

-- Configured sends for the top strip are discovered strictly from per-channel
-- Send gain descriptors so zero-send and mixed slots never invent controls.
local strip_sends = {}
local strip_send_labels = {}
for send = 1, 6 do
  local present = false
  for _, channel in ipairs(channels) do
    if channel_roles[channel].sends[send] ~= nil then
      present = true
      break
    end
  end
  if present then
    table.insert(strip_sends, send)
    table.insert(strip_send_labels, "Send " .. send)
  end
end

local sends = {}
for send = 1, 6 do
  if io_bus(nt.parameter(send .. ":Destination")) ~= nil or
      non_io(nt.parameter(send .. ":Pre/post")) ~= nil or
      non_io(nt.parameter(send .. ":Width")) ~= nil or
      io_output_mode(nt.parameter(send .. ":Output mode")) ~= nil then
    table.insert(sends, send)
  end
end

local function channel_display_name(channel)
  local roles = channel_roles[channel]
  local name = roles ~= nil and roles.name or nil
  if name ~= nil and name.display_value ~= nil and name.display_value ~= "" then
    return name.display_value
  end
  return "Channel " .. channel
end

local function mixer_strip_channels()
  local items = {}
  for _, channel in ipairs(channels) do
    local roles = channel_roles[channel]
    local input_left = roles.input_left
    local input_right = roles.input_right
    local gain = roles.gain
    local pan = roles.pan
    local mute = roles.mute
    local solo = roles.solo
    local name_param = roles.name
    local channel_sends = {}
    for _, send in ipairs(strip_sends) do
      local send_gain = roles.sends[send]
      table.insert(channel_sends, {
        number = send,
        label = "Send " .. send,
        parameter = send_gain ~= nil and send_gain.number or nil
      })
    end
    table.insert(items, {
      number = channel,
      code = string.format("CH %02d", channel),
      name = channel_display_name(channel),
      name_parameter = name_param ~= nil and name_param.number or nil,
      input_parameter = input_left ~= nil and input_left.number or nil,
      right_input_parameter = input_right ~= nil and input_right.number or nil,
      gain_parameter = gain ~= nil and gain.number or nil,
      pan_parameter = is_writable_pan(pan) and pan.number or nil,
      mute_parameter = mute ~= nil and mute.number or nil,
      solo_parameter = solo ~= nil and solo.number or nil,
      sends = channel_sends
    })
  end
  return items
end

local output_gain = non_io(nt.parameter("Output gain"))
local main_left_output = io_bus(nt.parameter("Left output"))
local main_right_output = io_bus(nt.parameter("Right output"))
local main_output_mode = io_output_mode(nt.parameter("Output mode"))

local function mixer_semantics()
  local descriptions = {}
  for _, channel in ipairs(channels) do
    local roles = channel_roles[channel]
    local gain = roles.gain
    local pan = roles.pan
    local mute = roles.mute
    local solo = roles.solo
    local parts = {}
    if gain ~= nil then
      table.insert(parts, "gain " .. display_value(gain))
    end
    if is_writable_pan(pan) then
      table.insert(parts, "pan " .. display_value(pan))
    end
    if mute ~= nil and mute.value ~= 0 then
      table.insert(parts, "muted")
    end
    if solo ~= nil and solo.value ~= 0 then
      table.insert(parts, "soloed")
    end
    table.insert(
      descriptions,
      "channel " .. channel ..
        (#parts > 0 and (" " .. table.concat(parts, ", ")) or "")
    )
  end
  if output_gain ~= nil then
    table.insert(descriptions, "main gain " .. display_value(output_gain))
  end
  return "Configured stereo mixer controls: " ..
    table.concat(descriptions, "; ") ..
    ". Controls represent configured gains and pan positions and are not live signal meters."
end

local root_children = {}
if #channels > 0 then
  table.insert(root_children, ui.mixer_strip {
    variant = "stereo",
    semantics_label = mixer_semantics(),
    send_labels = strip_send_labels,
    channels = mixer_strip_channels(),
    main_gain_parameter = output_gain ~= nil and output_gain.number or nil,
    main_output_parameter =
      main_left_output ~= nil and main_left_output.number or nil,
    main_secondary_output_parameter =
      main_right_output ~= nil and main_right_output.number or nil,
    main_output_mode_parameter =
      main_output_mode ~= nil and main_output_mode.number or nil
  })
elseif output_gain ~= nil then
  table.insert(root_children, ui.section {
    title = "Main mix",
    subtitle = "0 channels · " .. #sends .. " sends · " ..
      display_value(output_gain),
    children = {
      ui.slider {
        label = "Output gain",
        parameter = output_gain.number
      }
    }
  })
end

local send_configs = {}
for _, send in ipairs(sends) do
  local dest = io_bus(nt.parameter(send .. ":Destination"))
  local output_mode = io_output_mode(nt.parameter(send .. ":Output mode"))
  local pre_post = non_io(nt.parameter(send .. ":Pre/post"))
  local width = non_io(nt.parameter(send .. ":Width"))
  if dest ~= nil or pre_post ~= nil or width ~= nil or output_mode ~= nil then
    table.insert(send_configs, {
      number = send,
      label = "Send " .. send,
      destination_parameter = dest ~= nil and dest.number or nil,
      output_mode_parameter = output_mode ~= nil and output_mode.number or nil,
      position_parameter = pre_post ~= nil and pre_post.number or nil,
      width_parameter = width ~= nil and width.number or nil
    })
  end
end
table.insert(root_children, ui.section {
  title = "Sends",
  subtitle = #send_configs == 0 and "None configured" or #send_configs .. " configured",
  children = {
    ui.mixer_sends {
      sends = send_configs
    }
  }
})

for _, channel in ipairs(channels) do
  local roles = channel_roles[channel]
  local gain = roles.gain
  local pan = roles.pan
  local mute = roles.mute
  local solo = roles.solo
  local name = roles.name
  local children = {}
  if gain ~= nil then
    table.insert(children, ui.slider {
      label = "Gain",
      parameter = gain.number
    })
  end
  if pan ~= nil then
    table.insert(children, ui.slider {
      label = "Pan",
      parameter = pan.number
    })
  end
  if mute ~= nil then
    table.insert(children, ui.toggle {
      label = "Mute",
      parameter = mute.number
    })
  end
  if solo ~= nil then
    table.insert(children, ui.toggle {
      label = "Solo",
      parameter = solo.number
    })
  end
  for _, send in ipairs(strip_sends) do
    local send_gain = roles.sends[send]
    if send_gain ~= nil then
      table.insert(children, ui.slider {
        label = "Send " .. send,
        parameter = send_gain.number
      })
    end
  end

  local title = "Channel " .. channel
  if name ~= nil and name.display_value ~= nil and name.display_value ~= "" then
    title = title .. " · " .. name.display_value
  end
  local subtitle_parts = {}
  if gain ~= nil then
    table.insert(subtitle_parts, display_value(gain))
  end
  if pan ~= nil then
    table.insert(subtitle_parts, "pan " .. display_value(pan))
  end
  if mute ~= nil and mute.value ~= 0 then
    table.insert(subtitle_parts, "muted")
  end
  if solo ~= nil and solo.value ~= 0 then
    table.insert(subtitle_parts, "soloed")
  end
  if #children > 0 then
    table.insert(root_children, ui.section {
      title = title,
      subtitle = #subtitle_parts > 0 and table.concat(subtitle_parts, " · ") or nil,
      children = children
    })
  end
end

if #channels == 0 then
  table.insert(root_children, ui.text {
    text = "No stereo mixer channels were found in this slot.",
    style = "body"
  })
end

return {
  version = 1,
  title = "Mixer Stereo",
  root = ui.column {
    gap = 16,
    padding = 16,
    children = root_children
  }
}
