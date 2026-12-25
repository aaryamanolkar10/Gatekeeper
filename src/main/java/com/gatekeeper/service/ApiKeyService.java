package com.gatekeeper.service;

import com.gatekeeper.model.ApiKey;
import com.gatekeeper.repository.ApiKeyRepository;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.security.SecureRandom;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Base64;
import java.util.HexFormat;

@Service
public class ApiKeyService {
    private final ApiKeyRepository repository;
    private final SecureRandom random = new SecureRandom();

    public ApiKeyService(ApiKeyRepository repository) {
        this.repository = repository;
    }

    @Transactional
    public String generateKey() {
        String value = uniqueKeyValue();
        repository.save(new ApiKey(hash(value)));
        return value;
    }

    @Transactional
    public void registerBootstrapKey(String value) {
        if (value == null || value.isBlank()) {
            return;
        }
        String keyHash = hash(value);
        if (repository.findByKeyHash(keyHash).isEmpty()) {
            repository.save(new ApiKey(keyHash));
        }
    }

    @Transactional
    public String rotateKey(String currentKey) {
        ApiKey existing = repository.findByKeyHash(hash(currentKey))
                .orElseThrow(() -> new InvalidApiKeyException());
        String replacement = uniqueKeyValue();
        repository.save(new ApiKey(hash(replacement)));
        repository.delete(existing);
        return replacement;
    }

    @Transactional(readOnly = true)
    public boolean isValid(String value) {
        return value != null && !value.isBlank() && repository.findByKeyHash(hash(value)).isPresent();
    }

    private String uniqueKeyValue() {
        byte[] bytes = new byte[32];
        String value;
        do {
            random.nextBytes(bytes);
            value = "gk_" + Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
        } while (repository.findByKeyHash(hash(value)).isPresent());
        return value;
    }

    private String hash(String value) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException exception) {
            throw new IllegalStateException("SHA-256 is not available", exception);
        }
    }
}
