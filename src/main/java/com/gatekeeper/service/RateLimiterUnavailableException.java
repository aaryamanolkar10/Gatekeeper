package com.gatekeeper.service;

public class RateLimiterUnavailableException extends RuntimeException {
    public RateLimiterUnavailableException(Throwable cause) {
        super("The shared rate limiter is unavailable", cause);
    }
}
