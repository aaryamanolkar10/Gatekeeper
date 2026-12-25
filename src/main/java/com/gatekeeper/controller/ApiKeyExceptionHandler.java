package com.gatekeeper.controller;

import com.gatekeeper.dto.ErrorResponse;
import com.gatekeeper.service.InvalidApiKeyException;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.RestControllerAdvice;

@RestControllerAdvice
public class ApiKeyExceptionHandler {
    @ExceptionHandler(InvalidApiKeyException.class)
    public ResponseEntity<ErrorResponse> invalidApiKey(InvalidApiKeyException exception) {
        return ResponseEntity.status(HttpStatus.UNAUTHORIZED)
                .body(ErrorResponse.of("unauthorized", exception.getMessage()));
    }
}
