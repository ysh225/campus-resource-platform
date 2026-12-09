package edu.campus.seat;

import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.security.Principal;
import java.time.LocalDate;
import java.util.List;
import java.util.Map;
import java.util.UUID;

@RestController
@RequestMapping("/api")
class SeatAdminController {
    private final SeatMaintenance service;

    SeatAdminController(SeatMaintenance service) {
        this.service = service;
    }

    @GetMapping("/manage/rooms")
    List<SeatMaintenance.Room> rooms(Principal p) {
        return service.rooms(p.getName());
    }

    @PostMapping("/manage/rooms")
    @ResponseStatus(HttpStatus.CREATED)
    SeatMaintenance.Room createRoom(Principal p, @RequestBody SeatMaintenance.Room body) {
        return service.saveRoom(p.getName(), body.id() == null ? UUID.randomUUID().toString() : body.id(), body, true);
    }

    @PutMapping("/manage/rooms/{id}")
    SeatMaintenance.Room updateRoom(
            Principal p, @PathVariable String id, @RequestBody SeatMaintenance.Room body) {
        return service.saveRoom(p.getName(), id, body, false);
    }

    @DeleteMapping("/manage/rooms/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void retireRoom(Principal p, @PathVariable String id) {
        service.retireRoom(p.getName(), id);
    }

    @GetMapping("/manage/rooms/{roomId}/seats")
    List<SeatMaintenance.Seat> catalog(Principal p, @PathVariable String roomId) {
        return service.catalog(p.getName(), roomId);
    }

    @PostMapping("/manage/rooms/{roomId}/seats")
    @ResponseStatus(HttpStatus.CREATED)
    SeatMaintenance.Seat createSeat(
            Principal p, @PathVariable String roomId, @RequestBody SeatMaintenance.Seat body) {
        return service.saveSeat(p.getName(), roomId,
                body.id() == null ? UUID.randomUUID().toString() : body.id(), body, true);
    }

    @PutMapping("/manage/rooms/{roomId}/seats/{id}")
    SeatMaintenance.Seat updateSeat(
            Principal p,
            @PathVariable String roomId,
            @PathVariable String id,
            @RequestBody SeatMaintenance.Seat body) {
        return service.saveSeat(p.getName(), roomId, id, body, false);
    }

    @DeleteMapping("/manage/rooms/{roomId}/seats/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    void retireSeat(Principal p, @PathVariable String roomId, @PathVariable String id) {
        service.retireSeat(p.getName(), roomId, id);
    }

    @GetMapping("/manage/seat-settings")
    SeatMaintenance.Settings settings(Principal p) {
        return service.settings(p.getName());
    }

    @PutMapping("/manage/seat-settings")
    SeatMaintenance.Settings change(Principal p, @RequestBody SeatMaintenance.Settings settings) {
        return service.changeLimit(p.getName(), settings);
    }

    @GetMapping("/operations/seat-stats")
    List<SeatMaintenance.Stats> stats(
            Principal p,
            @RequestParam LocalDate date,
            @RequestParam(required = false) String roomId) {
        return service.stats(p.getName(), date, roomId);
    }

    @GetMapping("/operations/rooms/{roomId}/seats")
    List<SeatMaintenance.Seat> seatsForHistory(Principal actor, @PathVariable String roomId) {
        return service.seatsForHistory(actor.getName(), roomId);
    }

    @ExceptionHandler(ResponseStatusException.class)
    ResponseEntity<Map<String, String>> businessError(ResponseStatusException error) {
        return ResponseEntity.status(error.getStatusCode())
                .body(Map.of("message", error.getReason()));
    }
}
