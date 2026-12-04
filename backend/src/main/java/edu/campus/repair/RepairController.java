package edu.campus.repair;

import java.security.Principal;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

@RestController
@RequestMapping("/api/repairs")
class RepairController {
    record Report(String roomId, String description) {}
    record Assignment(String technician) {}
    record Note(String note) {}
    record Evaluation(Integer rating, String note) {}

    private final RepairOrders orders;

    RepairController(RepairOrders orders) { this.orders = orders; }

    @GetMapping("/rooms")
    List<RepairOrders.Choice> rooms(Principal actor) {
        return orders.choices(actor.getName());
    }

    @GetMapping
    List<RepairOrders.View> list(Principal actor) {
        return orders.list(actor.getName());
    }

    @PostMapping
    @ResponseStatus(HttpStatus.CREATED)
    RepairOrders.View report(Principal actor, @RequestBody Report request) {
        return orders.report(actor.getName(), request.roomId, request.description);
    }

    @GetMapping("/{id}/technicians")
    List<String> technicians(Principal actor, @PathVariable UUID id) {
        return orders.technicians(actor.getName(), id);
    }

    @PostMapping("/{id}/assign")
    RepairOrders.View assign(Principal actor, @PathVariable UUID id, @RequestBody Assignment request) {
        return orders.assign(actor.getName(), id, request.technician);
    }

    @PostMapping("/{id}/start")
    RepairOrders.View start(Principal actor, @PathVariable UUID id) {
        return orders.start(actor.getName(), id);
    }

    @PostMapping("/{id}/complete")
    RepairOrders.View complete(Principal actor, @PathVariable UUID id, @RequestBody Note request) {
        return orders.complete(actor.getName(), id, request.note);
    }

    @PostMapping("/{id}/accept")
    RepairOrders.View accept(Principal actor, @PathVariable UUID id, @RequestBody Evaluation request) {
        return orders.accept(actor.getName(), id, request.rating, request.note);
    }

    @PostMapping("/{id}/return")
    RepairOrders.View returnForRepair(Principal actor, @PathVariable UUID id, @RequestBody Note request) {
        return orders.returnForRepair(actor.getName(), id, request.note);
    }

    @ExceptionHandler(ResponseStatusException.class)
    ResponseEntity<Map<String, String>> error(ResponseStatusException ex) {
        return ResponseEntity.status(ex.getStatusCode()).body(Map.of("message", ex.getReason()));
    }
}
