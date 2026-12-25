package com.gatekeeper.config;

import com.gatekeeper.service.ApiKeyService;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.stereotype.Component;

@Component
public class ApiKeyProvisioner implements ApplicationRunner {
    private final ApiKeyService apiKeys;
    private final String bootstrapApiKey;

    public ApiKeyProvisioner(ApiKeyService apiKeys,
                             @Value("${gatekeeper.bootstrap-api-key:}") String bootstrapApiKey) {
        this.apiKeys = apiKeys;
        this.bootstrapApiKey = bootstrapApiKey;
    }

    @Override
    public void run(ApplicationArguments args) {
        apiKeys.registerBootstrapKey(bootstrapApiKey);
    }
}
