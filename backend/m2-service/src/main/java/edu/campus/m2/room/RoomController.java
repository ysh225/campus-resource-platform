package edu.campus.m2.room;

import edu.campus.common.ApiResponse;
import org.springframework.http.CacheControl;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;

@RestController
@RequestMapping("/api/m2")
public class RoomController {
    private final RoomService rooms;
    private final RoomApplicationRules rules;
    public RoomController(RoomService rooms, RoomApplicationRules rules) { this.rooms = rooms; this.rules = rules; }

    @GetMapping("/rooms")
    public ResponseEntity<?> search(@RequestParam(defaultValue = "1") int page,
                                    @RequestParam(defaultValue = "20") int size,
                                    @RequestParam(required = false) String buildingCode,
                                    @RequestParam(required = false) Integer minCapacity,
                                    @RequestParam(defaultValue = "false") boolean includeDisabled) {
        return result(rooms.search(page, size, buildingCode, minCapacity, includeDisabled));
    }
    @GetMapping("/rooms/{roomId}")
    public ResponseEntity<?> detail(@PathVariable String roomId) { return result(rooms.detail(roomId)); }
    @GetMapping("/application-options")
    public ResponseEntity<?> options() { return result(rules.options()); }
    @PostMapping("/rooms/{roomId}/check-application")
    public ResponseEntity<?> check(@PathVariable String roomId, @RequestBody RoomService.CheckRequest request) {
        return result(rooms.check(roomId, request));
    }
    private ResponseEntity<?> result(Object data) {
        return ResponseEntity.ok().cacheControl(CacheControl.noStore()).body(ApiResponse.ok(data));
    }
}
