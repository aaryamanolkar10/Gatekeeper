package com.gatekeeper;

import com.gatekeeper.service.ApiKeyService;
import org.junit.jupiter.api.MethodOrderer;
import org.junit.jupiter.api.Order;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestMethodOrder;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.annotation.DirtiesContext;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

@SpringBootTest(properties = {
        "spring.datasource.url=jdbc:h2:file:./target/gatekeeper-persistence-test;DB_CLOSE_ON_EXIT=FALSE",
        "spring.datasource.username=sa",
        "spring.datasource.password=",
        "spring.datasource.driver-class-name=org.h2.Driver",
        "spring.jpa.hibernate.ddl-auto=update"
})
@DirtiesContext(classMode = DirtiesContext.ClassMode.AFTER_EACH_TEST_METHOD)
@TestMethodOrder(MethodOrderer.OrderAnnotation.class)
class ApiKeyPersistenceTest {
    private static String persistedKey;

    @Autowired
    private ApiKeyService apiKeys;

    @Test
    @Order(1)
    void createsAKeyBeforeTheApplicationContextRestarts() {
        persistedKey = apiKeys.generateKey();
        assertNotNull(persistedKey);
        assertTrue(apiKeys.isValid(persistedKey));
    }

    @Test
    @Order(2)
    void validatesTheExistingKeyAfterTheApplicationContextRestarts() {
        assertNotNull(persistedKey, "the first test should have created a key");
        assertTrue(apiKeys.isValid(persistedKey));
        assertFalse(apiKeys.isValid("invalid-api-key"));
    }
}
