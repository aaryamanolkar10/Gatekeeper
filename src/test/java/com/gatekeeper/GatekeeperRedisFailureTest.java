package com.gatekeeper;

import com.gatekeeper.service.ApiKeyService;
import com.gatekeeper.service.RateLimiterUnavailableException;
import com.gatekeeper.service.TokenBucketService;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.web.servlet.MockMvc;

import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.doThrow;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

@SpringBootTest
@AutoConfigureMockMvc
class GatekeeperRedisFailureTest {
    @Autowired MockMvc mvc;
    @Autowired ApiKeyService apiKeys;

    @MockitoBean TokenBucketService buckets;

    @BeforeEach
    void registerKey() {
        apiKeys.registerBootstrapKey("redis-outage-test-key");
    }

    @Test
    void returnsServiceUnavailableWhenRedisRateLimitingFails() throws Exception {
        doThrow(new RateLimiterUnavailableException(new IllegalStateException("connection refused")))
                .when(buckets).consume(anyString());

        mvc.perform(get("/api/test").header("X-API-Key", "redis-outage-test-key"))
                .andExpect(status().isServiceUnavailable())
                .andExpect(jsonPath("$.error").value("rate_limiter_unavailable"));
    }
}
