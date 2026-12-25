package com.gatekeeper.service;

import com.gatekeeper.config.GatekeeperProperties;
import org.springframework.dao.DataAccessException;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.script.RedisScript;
import org.springframework.stereotype.Service;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.concurrent.TimeUnit;

@Service
public class TokenBucketService {
    private static final String KEY_PREFIX = "gatekeeper:rate-limit:v1:";
    private final StringRedisTemplate redis;
    private final RedisScript<List> tokenBucketScript;
    private final int capacity;
    private final long refillPeriodMillis;

    public TokenBucketService(StringRedisTemplate redis, RedisScript<List> tokenBucketScript,
                              GatekeeperProperties properties) {
        if (properties.capacity() <= 0 || properties.refillPeriodSeconds() <= 0) {
            throw new IllegalArgumentException("Rate limit capacity and refill period must be positive");
        }
        this.redis = redis;
        this.tokenBucketScript = tokenBucketScript;
        this.capacity = properties.capacity();
        this.refillPeriodMillis = TimeUnit.SECONDS.toMillis(properties.refillPeriodSeconds());
    }

    public Decision consume(String apiKey) {
        String redisKey = KEY_PREFIX + fingerprint(apiKey);
        try {
            List<?> result = redis.execute(tokenBucketScript, List.of(redisKey),
                    Integer.toString(capacity), Long.toString(refillPeriodMillis),
                    Long.toString(refillPeriodMillis));
            if (result == null || result.size() != 4) {
                throw new IllegalStateException("Unexpected response from Redis token bucket script");
            }
            return new Decision(number(result.get(0)).intValue() == 1,
                    number(result.get(1)).intValue(), number(result.get(2)).longValue(),
                    number(result.get(3)).longValue());
        } catch (DataAccessException exception) {
            throw new RateLimiterUnavailableException(exception);
        }
    }

    private Number number(Object value) {
        if (value instanceof Number number) {
            return number;
        }
        return Long.parseLong(value.toString());
    }

    private String fingerprint(String apiKey) {
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256")
                    .digest(apiKey.getBytes(StandardCharsets.UTF_8));
            return HexFormat.of().formatHex(digest);
        } catch (NoSuchAlgorithmException exception) {
            throw new IllegalStateException("SHA-256 is not available", exception);
        }
    }

    public record Decision(boolean allowed, int remaining, long retryAfterMillis, long resetAfterMillis) {
    }
}
