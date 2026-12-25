package com.gatekeeper;

import com.gatekeeper.service.ApiKeyService;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.gatekeeper.dto.ApiKeyResponse;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.web.servlet.MockMvc;

import java.util.UUID;

import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;
import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest
@AutoConfigureMockMvc
class GatekeeperApplicationTest {
    @Autowired MockMvc mvc;
    @Autowired ApiKeyService apiKeyService;
    @Autowired ObjectMapper objectMapper;
    private String testKey;

    @BeforeEach
    void provisionTestKey() {
        testKey = "test-key-" + UUID.randomUUID();
        apiKeyService.registerBootstrapKey(testKey);
    }

    @Test
    void validKeyReceivesJsonAndRateLimitHeaders() throws Exception {
        mvc.perform(get("/api/test").header("X-API-Key", testKey))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.allowed").value(true))
                .andExpect(header().string("RateLimit-Limit", "10"))
                .andExpect(header().exists("RateLimit-Remaining"));
    }

    @Test
    void missingAndInvalidKeysAreUnauthorized() throws Exception {
        mvc.perform(get("/api/test")).andExpect(status().isUnauthorized());
        mvc.perform(get("/api/test").header("X-API-Key", "invalid"))
                .andExpect(status().isUnauthorized()).andExpect(jsonPath("$.error").value("unauthorized"));
    }

    @Test
    void rejectsTheEleventhRequestWithRateLimitHeaders() throws Exception {
        for (int i = 0; i < 10; i++) mvc.perform(get("/api/test").header("X-API-Key", testKey))
                .andExpect(status().isOk());
        mvc.perform(get("/api/test").header("X-API-Key", testKey))
                .andExpect(status().isTooManyRequests())
                .andExpect(header().exists("Retry-After"))
                .andExpect(header().string("RateLimit-Remaining", "0"));
    }

    @Test
    void rotationInvalidatesOldKeyAndReturnsAWorkingReplacement() throws Exception {
        String response = mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders
                        .post("/api/keys/rotate").header("X-API-Key", testKey))
                .andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
        String replacement = objectMapper.readValue(response, ApiKeyResponse.class).apiKey();

        assertNotEquals(testKey, replacement);
        assertFalse(apiKeyService.isValid(testKey));
        assertTrue(apiKeyService.isValid(replacement));
        mvc.perform(get("/api/test").header("X-API-Key", testKey)).andExpect(status().isUnauthorized());
        mvc.perform(get("/api/test").header("X-API-Key", replacement)).andExpect(status().isOk());
    }

    @Test
    void issuedKeysHaveIndependentRateLimitBuckets() throws Exception {
        String response = mvc.perform(org.springframework.test.web.servlet.request.MockMvcRequestBuilders
                        .post("/api/keys").header("X-API-Key", testKey))
                .andExpect(status().isCreated()).andReturn().getResponse().getContentAsString();
        String secondKey = objectMapper.readValue(response, ApiKeyResponse.class).apiKey();

        for (int i = 0; i < 10; i++) {
            mvc.perform(get("/api/test").header("X-API-Key", testKey)).andExpect(status().isOk());
        }
        mvc.perform(get("/api/test").header("X-API-Key", testKey)).andExpect(status().isTooManyRequests());
        mvc.perform(get("/api/test").header("X-API-Key", secondKey)).andExpect(status().isOk());
    }
}
