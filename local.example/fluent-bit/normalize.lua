-- Normalize one Fluent Bit record to the provider-neutral runtime.log.v1
-- contract. This uses only Lua's standard library, so the upstream
-- fluent/fluent-bit image remains an unmodified external image.

local function lower(value)
  return string.lower(value or "")
end

local function case_insensitive_literal(value)
  local escaped = value:gsub("([^%w])", "%%%1")
  return escaped:gsub("%a", function(char)
    return "[" .. string.lower(char) .. string.upper(char) .. "]"
  end)
end

local rate_state = {}
local rate_calls = 0
local rate_limit = 3
local rate_window = 60

local function throttled(service, now)
  rate_calls = rate_calls + 1
  if rate_calls % 256 == 0 then
    for key, state in pairs(rate_state) do
      if now - state.window_start >= rate_window * 2 then
        rate_state[key] = nil
      end
    end
  end

  local state = rate_state[service]
  if state == nil or now < state.window_start or now - state.window_start >= rate_window then
    rate_state[service] = {window_start = now, count = 1}
    return false
  end
  if state.count >= rate_limit then
    return true
  end
  state.count = state.count + 1
  return false
end

local function contains_error_signal(value)
  return string.find(value, "%f[%w]error%f[%W]") ~= nil
      or string.find(value, "%f[%w]fatal%f[%W]") ~= nil
      or string.find(value, "%f[%w]panic%f[%W]") ~= nil
      or string.find(value, "%f[%w]critical%f[%W]") ~= nil
      or string.find(value, "%f[%w]crit%f[%W]") ~= nil
      or string.find(value, "%[err%]") ~= nil
      or string.find(value, "%[error%]") ~= nil
      or string.find(value, "%[crit%]") ~= nil
      or string.find(value, "%[emerg%]") ~= nil
      or string.find(value, "%f[%d]5%d%d%f[%D]") ~= nil
end

local function contains_critical_signal(value)
  return string.find(value, "%f[%w]fatal%f[%W]") ~= nil
      or string.find(value, "%f[%w]panic%f[%W]") ~= nil
      or string.find(value, "%f[%w]critical%f[%W]") ~= nil
      or string.find(value, "%f[%w]crit%f[%W]") ~= nil
      or string.find(value, "%[crit%]") ~= nil
      or string.find(value, "%[emerg%]") ~= nil
end

local function hash(value)
  -- Small bounded fingerprint; dedupe is an aid, not a cryptographic secret.
  -- Keep the arithmetic Lua 5.1-compatible (the upstream image embeds LuaJIT).
  local h = 2166136261
  for i = 1, #value do
    h = (h * 16777619 + string.byte(value, i)) % 4294967296
  end
  return string.format("%08x", h)
end

local function redact(value)
  local out = value
  -- Redact bearer credentials first. Otherwise an assignment such as
  -- "Authorization: Bearer token" would hide only the word "Bearer" and
  -- leave the credential behind.
  out = out:gsub("(" .. case_insensitive_literal("bearer") .. "%s+)%S+", "%1[REDACTED]")
  for _, key in ipairs({
    "authorization",
    "cookie",
    "x-webhook-token",
    "api_key",
    "api-key",
    "apikey",
    "token",
    "password",
    "secret",
  }) do
    out = out:gsub(
      "(" .. case_insensitive_literal(key) .. "[\"']?%s*[:=]%s*)[^\r\n]*",
      "%1[REDACTED_SECRET]"
    )
  end
  if #out > 800 then
    local last = 797
    -- Do not split a UTF-8 code point at the byte limit.
    while last > 0 and string.byte(out, last + 1) >= 128
        and string.byte(out, last + 1) < 192 do
      last = last - 1
    end
    out = string.sub(out, 1, last) .. "..."
  end
  return out
end

local function json_string(value)
  return '"' .. value:gsub('[%z\1-\31\\"]', function(char)
    return string.format("\\u%04x", string.byte(char))
  end) .. '"'
end

local function event_body(event)
  local fields = {}
  for _, key in ipairs({"schema_version", "category", "severity", "service",
      "container", "message", "observed_at", "dedupe_key"}) do
    fields[#fields + 1] = json_string(key) .. ":" .. json_string(event[key])
  end
  return "{" .. table.concat(fields, ",") .. "}"
end

function normalize(tag, timestamp, record)
  local source = tostring(record["source_file"] or "")
  local service = string.match(source, "/runtime%-inputs/([^/]+)/")
  if service == nil or service == "" then
    return -1, timestamp, record
  end

  -- Runtime's own files are never fed back into Telegram.
  local service_lower = lower(service)
  if service_lower == "runtime" or string.sub(service_lower, 1, 8) == "runtime-"
      or service_lower == "general-webhook"
      or service_lower == "docker-api-proxy" or service_lower == "docker-status-monitor"
      or service_lower == "vector" or service_lower == "fluent-bit" then
    return -1, timestamp, record
  end

  local raw = record["log"] or record["message"] or record["msg"] or ""
  raw = tostring(raw)
  local lowered = lower(raw)
  if not contains_error_signal(lowered) then
    return -1, timestamp, record
  end

  local seconds = tonumber(timestamp) or os.time()
  if throttled(service, math.floor(seconds)) then
    return -1, timestamp, record
  end

  local message = redact(raw)
  local severity = "warn"
  if contains_critical_signal(lowered) then
    severity = "critical"
  end

  local observed = os.date("!%Y-%m-%dT%H:%M:%SZ", math.floor(seconds))
  local output = {
    schema_version = "runtime.log.v1",
    category = "log",
    severity = severity,
    service = service,
    container = service,
    message = message,
    observed_at = observed,
    dedupe_key = service .. ".log." .. severity .. "." .. hash(message),
  }
  output.body = event_body(output)
  output.headers = {["Content-Type"] = "application/json"}
  return 1, timestamp, output
end
