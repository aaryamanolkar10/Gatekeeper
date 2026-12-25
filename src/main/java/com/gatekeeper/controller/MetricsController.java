package com.gatekeeper.controller;

import com.gatekeeper.service.RequestMetricsService;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class MetricsController {
    private final RequestMetricsService metrics;

    public MetricsController(RequestMetricsService metrics) {
        this.metrics = metrics;
    }

    @GetMapping("/api/metrics")
    public RequestMetricsService.Snapshot metrics() {
        return metrics.snapshot();
    }
}
