package edu.campus.approval;

import org.springframework.http.*;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.security.Principal;
import java.util.List;
import java.util.Map;
import java.util.UUID;

@RestController
@RequestMapping("/api/room-applications")
class RoomApplications {
    private final ApplicationWorkflow flow;

    RoomApplications(ApplicationWorkflow flow) {
        this.flow = flow;
    }

    @GetMapping("/rooms")
    List<ApplicationWorkflow.RoomChoice> choices(Principal actor) {
        return flow.choices(actor.getName());
    }

    @GetMapping
    List<ApplicationWorkflow.View> list(Principal actor, @RequestParam(defaultValue = "false") boolean mine) {
        return mine ? flow.mine(actor.getName()) : flow.list(actor.getName());
    }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    ApplicationWorkflow.View submit(
            Principal actor, @RequestBody ApplicationWorkflow.Submission request) {
        return flow.submit(actor.getName(), request);
    }

    @PostMapping("/{id}/decisions")
    ApplicationWorkflow.View decide(
            Principal actor,
            @PathVariable UUID id,
            @RequestBody ApplicationWorkflow.Decision request) {
        var view = flow.decide(actor.getName(), id, request);
        if (view.status().equals("EXPIRED"))
            throw new ResponseStatusException(HttpStatus.CONFLICT, view.reason());
        return view;
    }

    @ExceptionHandler(ResponseStatusException.class)
    ResponseEntity<Map<String, String>> error(ResponseStatusException e) {
        return ResponseEntity.status(e.getStatusCode()).body(Map.of("message", e.getReason()));
    }
}
