package com.gatekeeper.service;

import com.gatekeeper.config.GatekeeperProperties;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.data.redis.connection.lettuce.LettuceConnectionFactory;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.data.redis.core.script.RedisScript;

import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.function.IntFunction;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

@SpringBootTest
class TokenBucketConcurrencyTest {
    private static final int REQUEST_COUNT = 100;

    @Autowired TokenBucketService service;
    @Autowired StringRedisTemplate redis;
    @Autowired RedisScript<List> tokenBucketScript;
    @Value("${spring.data.redis.password:}") String redisPassword;

    @Test
    void acceptsNoMoreThanCapacityForOneHundredSimultaneousRequestsOnOneKey()
            throws InterruptedException, ExecutionException {
        String key = "shared-" + UUID.randomUUID();
        long accepted = executeSimultaneously(service, ignored -> key);

        assertEquals(10, accepted);
    }

    @Test
    void maintainsIndependentBucketsForTenKeysReceivingTenSimultaneousRequestsEach()
            throws InterruptedException, ExecutionException {
        String prefix = "multi-" + UUID.randomUUID() + "-";
        long accepted = executeSimultaneously(service, index -> prefix + (index % 10));

        assertEquals(REQUEST_COUNT, accepted);
    }

    @Test
    void refillsSafelyAcrossRepeatedConcurrentBursts()
            throws InterruptedException, ExecutionException {
        TokenBucketService gradualRefill = new TokenBucketService(redis, tokenBucketScript,
                new GatekeeperProperties(10, 20));
        String key = "refill-race-" + UUID.randomUUID();

        assertEquals(10, executeSimultaneously(gradualRefill, ignored -> key));
        assertEquals(0, executeSimultaneously(gradualRefill, ignored -> key));
        for (int refill = 0; refill < 2; refill++) {
            TimeUnit.MILLISECONDS.sleep(2_100);
            assertEquals(1, executeSimultaneously(gradualRefill, ignored -> key));
        }
    }

    @Test
    void separateServiceInstancesShareTheSameRedisBucket() {
        LettuceConnectionFactory secondFactory = new LettuceConnectionFactory("localhost", 6379);
        try {
            secondFactory.setPassword(redisPassword);
            secondFactory.afterPropertiesSet();
            StringRedisTemplate secondRedis = new StringRedisTemplate(secondFactory);
            secondRedis.afterPropertiesSet();
            TokenBucketService secondInstance = new TokenBucketService(secondRedis, tokenBucketScript,
                    new GatekeeperProperties(10, 60));
            String key = "two-instances-" + UUID.randomUUID();

            for (int i = 0; i < 6; i++) assertTrue(service.consume(key).allowed());
            int acceptedBySecondInstance = 0;
            for (int i = 0; i < 5; i++) {
                if (secondInstance.consume(key).allowed()) acceptedBySecondInstance++;
            }

            assertEquals(4, acceptedBySecondInstance);
        } finally {
            secondFactory.destroy();
        }
    }

    private long executeSimultaneously(TokenBucketService target, IntFunction<String> keyForRequest)
            throws InterruptedException, ExecutionException {
        ExecutorService executor = Executors.newFixedThreadPool(REQUEST_COUNT);
        CountDownLatch ready = new CountDownLatch(REQUEST_COUNT);
        CountDownLatch start = new CountDownLatch(1);
        List<Future<Boolean>> results = new ArrayList<>(REQUEST_COUNT);

        try {
            for (int i = 0; i < REQUEST_COUNT; i++) {
                String key = keyForRequest.apply(i);
                results.add(executor.submit(() -> {
                    ready.countDown();
                    start.await();
                    return target.consume(key).allowed();
                }));
            }

            assertTrue(ready.await(10, TimeUnit.SECONDS), "all request workers should be ready");
            start.countDown();

            long accepted = 0;
            for (Future<Boolean> result : results) {
                if (result.get()) accepted++;
            }
            return accepted;
        } finally {
            start.countDown();
            executor.shutdownNow();
            assertTrue(executor.awaitTermination(10, TimeUnit.SECONDS), "request workers should terminate");
        }
    }
}
