package edu.campus.seat;

import edu.campus.contract.RoomDirectory;
import edu.campus.contract.RoomDirectory.RoomInfo;
import edu.campus.contract.SeatAllocations;
import edu.campus.contract.SeatAllocations.*;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

@RestController
@RequestMapping("/internal/seat/rooms")
class InternalSeatController {
    private final RoomDirectory rooms;
    private final SeatAllocations seats;

    InternalSeatController(RoomDirectory rooms, SeatAllocations seats) {
        this.rooms = rooms;
        this.seats = seats;
    }

    @GetMapping List<RoomInfo> rooms() { return rooms.catalog(); }

    @GetMapping("/{room}") RoomInfo room(@PathVariable String room) { return rooms.room(room); }

    @PutMapping("/{room}/holds/{id}") @ResponseStatus(HttpStatus.NO_CONTENT)
    void hold(@PathVariable String room, @PathVariable UUID id, @RequestBody Hold hold) {
        seats.occupy(room,id,hold.start(),hold.end(),hold.applicantDepartment(),hold.reference(),hold.deadline(),hold.attemptId());
    }

    @DeleteMapping("/{room}/holds/{id}") @ResponseStatus(HttpStatus.NO_CONTENT)
    void release(@PathVariable String room, @PathVariable UUID id) { seats.release(room,id); }

    @PutMapping("/{room}/repairs/{id}")
    List<UUID> start(@PathVariable String room, @PathVariable UUID id, @RequestBody RepairStart request) {
        requireActor(request.actor());
        if (request.reference() == null || request.reference().isBlank())
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST,"维修单号缺失");
        return seats.startRepair(room,id,request.actor(),request.reference());
    }

    @PutMapping("/{room}/repairs/{id}/release") @ResponseStatus(HttpStatus.NO_CONTENT)
    void reopen(@PathVariable String room, @PathVariable UUID id, @RequestBody RepairRelease request) {
        requireActor(request.actor());
        seats.releaseRepair(room,id,request.actor());
    }

    @GetMapping("/{room}/repairs/{id}/receipt")
    RepairReceipt receipt(@PathVariable String room, @PathVariable UUID id) {
        return seats.repairReceipt(room,id);
    }

    private static void requireActor(String actor) {
        if (actor == null || actor.isBlank()) throw new ResponseStatusException(HttpStatus.BAD_REQUEST,"维修操作者缺失");
    }

    @ExceptionHandler(ResponseStatusException.class)
    ResponseEntity<Map<String,String>> error(ResponseStatusException failure) {
        String code = switch (failure.getStatusCode().value()) {
            case 400 -> "M1_INVALID_REQUEST";
            case 403 -> "M1_FORBIDDEN";
            case 404 -> "M1_RESOURCE_NOT_FOUND";
            case 409 -> "M1_STATE_CONFLICT";
            default -> "M1_INTERNAL_REQUEST_REJECTED";
        };
        Map<String,String> body = new LinkedHashMap<>();
        body.put("code", code);
        body.put("message", failure.getReason() == null ? "Seat request rejected" : failure.getReason());
        return ResponseEntity.status(failure.getStatusCode()).body(body);
    }
}
