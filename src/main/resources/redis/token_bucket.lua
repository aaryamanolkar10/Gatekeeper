local key = KEYS[1]
local capacity = tonumber(ARGV[1])
local refill_period_ms = tonumber(ARGV[2])
local expiration_ms = tonumber(ARGV[3])
local scale = 1000000
local capacity_scaled = capacity * scale

local redis_time = redis.call('TIME')
local now_ms = tonumber(redis_time[1]) * 1000 + math.floor(tonumber(redis_time[2]) / 1000)
local stored = redis.call('HMGET', key, 'tokens', 'last_refill_ms')
local tokens

if stored[1] == false then
    tokens = capacity_scaled
else
    tokens = tonumber(stored[1])
    local last_refill_ms = tonumber(stored[2])
    local elapsed_ms = math.max(0, now_ms - last_refill_ms)
    tokens = math.min(capacity_scaled, tokens + elapsed_ms * capacity_scaled / refill_period_ms)
end

local allowed = 0
local retry_after_ms = 0
if tokens >= scale then
    tokens = tokens - scale
    allowed = 1
else
    retry_after_ms = math.max(1, math.ceil((scale - tokens) * refill_period_ms / capacity_scaled))
end

local remaining = math.floor(tokens / scale)
local reset_after_ms = math.max(1, math.ceil((capacity_scaled - tokens) * refill_period_ms / capacity_scaled))
redis.call('HSET', key, 'tokens', tostring(tokens), 'last_refill_ms', tostring(now_ms))
redis.call('PEXPIRE', key, expiration_ms)

return {allowed, remaining, retry_after_ms, reset_after_ms}
