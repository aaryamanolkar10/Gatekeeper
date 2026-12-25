package com.gatekeeper.service;

import com.gatekeeper.model.ApiKey;
import com.gatekeeper.repository.ApiKeyRepository;
import org.junit.jupiter.api.Test;

import java.util.Optional;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.*;

class ApiKeyServiceTest {
    @Test
    void generatesUniqueKeysAndValidatesKnownKeys() {
        ApiKeyRepository repository = mock(ApiKeyRepository.class);
        when(repository.findByKeyHash(anyString())).thenReturn(Optional.empty());
        when(repository.save(any(ApiKey.class))).thenAnswer(invocation -> invocation.getArgument(0));
        ApiKeyService service = new ApiKeyService(repository);

        String first = service.generateKey();
        String second = service.generateKey();
        assertNotEquals(first, second);
        assertTrue(first.startsWith("gk_"));
        var savedKeys = org.mockito.ArgumentCaptor.forClass(ApiKey.class);
        verify(repository, times(2)).save(savedKeys.capture());
        assertEquals(64, savedKeys.getAllValues().get(0).getKeyHash().length());
        assertNotEquals(first, savedKeys.getAllValues().get(0).getKeyHash());

        String knownHash = hash("known");
        when(repository.findByKeyHash(knownHash)).thenReturn(Optional.of(new ApiKey(knownHash)));
        assertTrue(service.isValid("known"));
        assertFalse(service.isValid("unknown"));
        assertFalse(service.isValid(null));
    }

    private String hash(String value) {
        try {
            return java.util.HexFormat.of().formatHex(java.security.MessageDigest.getInstance("SHA-256")
                    .digest(value.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
        } catch (java.security.NoSuchAlgorithmException exception) {
            throw new AssertionError(exception);
        }
    }
}
