package com.gatekeeper.controller;

import com.gatekeeper.dto.TestResponse;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
public class TestController {
    @GetMapping("/api/test")
    public TestResponse test() {
        return new TestResponse("Gatekeeper is allowing this request.", true);
    }
}
