package com.gatekeeper.service;

import com.gatekeeper.config.GatekeeperProperties;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.script.RedisScript;

import java.util.List;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest
class TokenBucketServiceTest {
    @Autowired TokenBucketService service;
    @Autowired StringRedisTemplate redis;
    @Autowired RedisScript<List> tokenBucketScript;

    @Test
    void allowsTenRequestsThenRejectsTheEleventh() {
        String key = "capacity-" + UUID.randomUUID();
        for (int i = 0; i < 10; i++) assertTrue(service.consume(key).allowed());
        TokenBucketService.Decision blocked = service.consume(key);
        assertFalse(blocked.allowed());
        assertTrue(blocked.retryAfterMillis() > 0);
    }

    @Test
    void refillsTokensAfterTheConfiguredInterval() throws InterruptedException {
        TokenBucketService fastRefill = new TokenBucketService(redis, tokenBucketScript,
                new GatekeeperProperties(2, 4));
        String key = "refill-" + UUID.randomUUID();

        assertTrue(fastRefill.consume(key).allowed());
        assertTrue(fastRefill.consume(key).allowed());
        assertFalse(fastRefill.consume(key).allowed());
        TimeUnit.MILLISECONDS.sleep(2_200);
        assertTrue(fastRefill.consume(key).allowed());
        assertFalse(fastRefill.consume(key).allowed());
    }

    @Test
    void maintainsIndependentBucketsForDifferentKeys() {
        String first = "first-" + UUID.randomUUID();
        String second = "second-" + UUID.randomUUID();
        for (int i = 0; i < 10; i++) assertTrue(service.consume(first).allowed());
        assertFalse(service.consume(first).allowed());
        for (int i = 0; i < 10; i++) assertTrue(service.consume(second).allowed());
        assertFalse(service.consume(second).allowed());
    }

    @Test
    void hashesApiKeysAndExpiresInactiveRedisEntries() throws Exception {
        String apiKey = "raw-test-key-" + UUID.randomUUID();
        assertTrue(service.consume(apiKey).allowed());

        Set<String> keys = redis.keys("gatekeeper:rate-limit:v1:*");
        assertNotNull(keys);
        String hash = java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256")
                .digest(apiKey.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
        String bucketKey = "gatekeeper:rate-limit:v1:" + hash;
        assertTrue(keys.contains(bucketKey));
        assertTrue(bucketKey.matches("gatekeeper:rate-limit:v1:[0-9a-f]{64}"));
        long ttl = redis.getExpire(bucketKey, TimeUnit.SECONDS);
        assertTrue(ttl > 0 && ttl <= 60, "bucket should expire after the full refill interval");
    }

    @Test
    void failsClosedWhenRedisCannotBeReached() {
        org.springframework.data.redis.connection.lettuce.LettuceConnectionFactory unavailableFactory =
                new org.springframework.data.redis.connection.lettuce.LettuceConnectionFactory("127.0.0.1", 1);
        try {
            unavailableFactory.afterPropertiesSet();
            StringRedisTemplate unavailableRedis = new StringRedisTemplate(unavailableFactory);
            TokenBucketService unavailableService = new TokenBucketService(unavailableRedis, tokenBucketScript,
                    new GatekeeperProperties(10, 60));
            assertThrows(RateLimiterUnavailableException.class, () -> unavailableService.consume("some-key"));
        } finally {
            unavailableFactory.destroy();
        }
    }
}
