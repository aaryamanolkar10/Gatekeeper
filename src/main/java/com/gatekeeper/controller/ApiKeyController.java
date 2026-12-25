package com.gatekeeper.controller;

import com.gatekeeper.dto.ApiKeyResponse;
import com.gatekeeper.filter.GatekeeperFilter;
import com.gatekeeper.service.ApiKeyService;
import com.gatekeeper.service.InvalidApiKeyException;
import org.springframework.http.HttpStatus;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api/keys")
public class ApiKeyController {
    private final ApiKeyService apiKeys;

    public ApiKeyController(ApiKeyService apiKeys) {
        this.apiKeys = apiKeys;
    }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    public ApiKeyResponse issue(@RequestHeader(value = GatekeeperFilter.API_KEY_HEADER, required = false) String callerKey) {
        requireValid(callerKey);
        return new ApiKeyResponse(apiKeys.generateKey());
    }

    @PostMapping("/rotate")
    public ApiKeyResponse rotate(@RequestHeader(value = GatekeeperFilter.API_KEY_HEADER, required = false) String currentKey) {
        requireValid(currentKey);
        return new ApiKeyResponse(apiKeys.rotateKey(currentKey));
    }

    private void requireValid(String key) {
        if (!apiKeys.isValid(key)) {
            throw new InvalidApiKeyException();
        }
    }
}
