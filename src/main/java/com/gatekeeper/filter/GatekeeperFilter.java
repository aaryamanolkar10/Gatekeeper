package com.gatekeeper.filter;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.gatekeeper.dto.ErrorResponse;
import com.gatekeeper.service.ApiKeyService;
import com.gatekeeper.service.RequestMetricsService;
import com.gatekeeper.service.RateLimiterUnavailableException;
import com.gatekeeper.service.TokenBucketService;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;

import java.io.IOException;

@Component
public class GatekeeperFilter extends OncePerRequestFilter {
    public static final String API_KEY_HEADER = "X-API-Key";
    private final ApiKeyService apiKeys;
    private final TokenBucketService buckets;
    private final RequestMetricsService metrics;
    private final ObjectMapper mapper;
    private final int limit;

    public GatekeeperFilter(ApiKeyService apiKeys, TokenBucketService buckets,
                            RequestMetricsService metrics, ObjectMapper mapper,
                            com.gatekeeper.config.GatekeeperProperties properties) {
        this.apiKeys = apiKeys;
        this.buckets = buckets;
        this.metrics = metrics;
        this.mapper = mapper;
        this.limit = properties.capacity();
    }

    @Override
    protected boolean shouldNotFilter(HttpServletRequest request) {
        return false;
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response,
                                    FilterChain chain) throws ServletException, IOException {
        long started = System.nanoTime();
        try {
            if (request.getRequestURI().equals("/api/test")) {
                String key = request.getHeader(API_KEY_HEADER);
                if (!apiKeys.isValid(key)) {
                    writeError(response, HttpServletResponse.SC_UNAUTHORIZED, "unauthorized", "A valid X-API-Key header is required.");
                    return;
                }
                TokenBucketService.Decision decision;
                try {
                    decision = buckets.consume(key);
                } catch (RateLimiterUnavailableException exception) {
                    response.setHeader("RateLimit-Limit", Integer.toString(limit));
                    writeError(response, HttpServletResponse.SC_SERVICE_UNAVAILABLE,
                            "rate_limiter_unavailable", "Rate limiting is temporarily unavailable.");
                    return;
                }
                response.setHeader("RateLimit-Limit", Integer.toString(limit));
                response.setHeader("RateLimit-Remaining", Integer.toString(decision.remaining()));
                response.setHeader("RateLimit-Reset", Long.toString(Math.max(1, (decision.resetAfterMillis() + 999) / 1000)));
                if (!decision.allowed()) {
                    response.setHeader("Retry-After", Long.toString(Math.max(1, (decision.retryAfterMillis() + 999) / 1000)));
                    writeError(response, 429, "rate_limit_exceeded", "Request limit exceeded. Please retry after the indicated delay.");
                    return;
                }
            }
            chain.doFilter(request, response);
        } finally {
            metrics.record(response.getStatus(), (System.nanoTime() - started) / 1_000_000);
        }
    }

    private void writeError(HttpServletResponse response, int status, String error, String message) throws IOException {
        response.setStatus(status);
        response.setContentType("application/json");
        mapper.writeValue(response.getOutputStream(), ErrorResponse.of(error, message));
    }
}
