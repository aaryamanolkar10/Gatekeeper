package com.gatekeeper.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

@ConfigurationProperties(prefix = "gatekeeper.rate-limit")
public record GatekeeperProperties(int capacity, long refillPeriodSeconds) {
}
