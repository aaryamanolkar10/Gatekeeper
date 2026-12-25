package com.gatekeeper.model;

import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.GeneratedValue;
import jakarta.persistence.GenerationType;
import jakarta.persistence.Id;
import jakarta.persistence.Index;
import jakarta.persistence.Table;

@Entity
@Table(name = "api_keys", indexes = {
        @Index(name = "uk_api_keys_key_hash", columnList = "key_hash", unique = true)
})
public class ApiKey {
    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    @Column(name = "key_hash", nullable = false, length = 64)
    private String keyHash;

    protected ApiKey() {
    }

    public ApiKey(String keyHash) {
        this.keyHash = keyHash;
    }

    public Long getId() {
        return id;
    }

    public String getKeyHash() {
        return keyHash;
    }
}
