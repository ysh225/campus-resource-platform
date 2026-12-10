package edu.campus.seat;

import java.security.Principal;
import java.time.LocalDate;
import java.util.List;
import java.util.Map;
import java.util.UUID;

import org.springframework.http.CacheControl;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.http.converter.HttpMessageNotReadableException;
import org.springframework.web.bind.MissingServletRequestParameterException;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.method.annotation.MethodArgumentTypeMismatchException;
import org.springframework.web.server.ResponseStatusException;

@RestController
@RequestMapping("/api")
class SeatController {
    record Booking(String seatId, LocalDate date, Integer startHour, Integer endHour) {}
    record CheckIn(String code) {}

    private final SeatService seats;

    SeatController(SeatService seats) { this.seats = seats; }

    @GetMapping("/rooms")
    List<SeatService.Room> rooms(Principal principal) {
        return seats.rooms(principal.getName());
    }

    @GetMapping("/rooms/time")
    SeatService.CampusTime time() {
        return seats.time();
    }

    @GetMapping("/seats")
    List<SeatService.Seat> search(Principal principal, @RequestParam LocalDate date, @RequestParam Integer startHour,
                                  @RequestParam Integer endHour, @RequestParam(required=false) String roomId,
                                  @RequestParam(required=false) String outlet, @RequestParam(required=false) String building) {
        return seats.search(principal.getName(), date, startHour, endHour, roomId, outlet, building);
    }

    @GetMapping("/rooms/{roomId}/check-in-code")
    ResponseEntity<SeatService.DoorCode> code(Principal principal, @PathVariable String roomId) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(seats.displayCode(principal.getName(), roomId));
    }

    @PostMapping("/reservations")
    @ResponseStatus(HttpStatus.CREATED)
    SeatService.Reservation create(Principal principal, @RequestBody Booking booking) {
        return seats.book(principal.getName(), booking.seatId(), booking.date(), booking.startHour(), booking.endHour());
    }

    @GetMapping("/reservations")
    List<SeatService.Reservation> history(Principal principal) {
        return seats.history(principal.getName());
    }

    @PostMapping("/reservations/{id}/check-in")
    SeatService.Reservation checkIn(Principal principal, @PathVariable UUID id, @RequestBody CheckIn input) {
        return seats.checkIn(principal.getName(),id,input.code());
    }

    @ExceptionHandler(ResponseStatusException.class)
    ResponseEntity<Map<String,String>> businessError(ResponseStatusException error) {
        return ResponseEntity.status(error.getStatusCode()).body(Map.of("message",error.getReason()));
    }

    @ExceptionHandler({MissingServletRequestParameterException.class, MethodArgumentTypeMismatchException.class,
                       HttpMessageNotReadableException.class})
    @ResponseStatus(HttpStatus.BAD_REQUEST)
    Map<String,String> invalidInput() {
        return Map.of("message","请求参数无效，请核对日期、时段或预约编号");
    }
}
