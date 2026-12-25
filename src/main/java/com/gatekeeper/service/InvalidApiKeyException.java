package com.gatekeeper.service;

public class InvalidApiKeyException extends RuntimeException {
    public InvalidApiKeyException() {
        super("A valid X-API-Key header is required.");
    }
}
