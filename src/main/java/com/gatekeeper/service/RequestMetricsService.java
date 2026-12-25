package com.gatekeeper.service;

import org.springframework.stereotype.Service;

import java.util.concurrent.atomic.LongAdder;

@Service
public class RequestMetricsService {
    private final LongAdder total = new LongAdder();
    private final LongAdder accepted = new LongAdder();
    private final LongAdder rejected = new LongAdder();
    private final LongAdder unauthorized = new LongAdder();
    private final LongAdder rateLimited = new LongAdder();
    private final LongAdder serviceUnavailable = new LongAdder();
    private final LongAdder totalLatencyMillis = new LongAdder();
    private final com.gatekeeper.config.GatekeeperProperties rateLimit;

    public RequestMetricsService(com.gatekeeper.config.GatekeeperProperties rateLimit) {
        this.rateLimit = rateLimit;
    }

    public void record(int status, long latencyMillis) {
        total.increment();
        (status < 400 ? accepted : rejected).increment();
        if (status == 401) unauthorized.increment();
        if (status == 429) rateLimited.increment();
        if (status == 503) serviceUnavailable.increment();
        totalLatencyMillis.add(latencyMillis);
    }

    public Snapshot snapshot() {
        long count = total.sum();
        return new Snapshot(count, accepted.sum(), rejected.sum(), unauthorized.sum(), rateLimited.sum(),
                serviceUnavailable.sum(), totalLatencyMillis.sum(),
                count == 0 ? 0 : (double) totalLatencyMillis.sum() / count,
                rateLimit.capacity(), rateLimit.refillPeriodSeconds());
    }

    public record Snapshot(long totalRequests, long acceptedRequests, long rejectedRequests,
                           long unauthorizedRequests, long rateLimitedRequests, long serviceUnavailableRequests,
                           long totalLatencyMillis, double averageLatencyMillis,
                           int rateLimitCapacity, long rateLimitRefillPeriodSeconds) {
    }
}
