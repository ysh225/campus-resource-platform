package edu.campus.seat;

import static org.mockito.Mockito.when;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import edu.campus.contract.RoomDirectory;
import edu.campus.contract.SeatAllocations;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.http.HttpStatus;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.server.ResponseStatusException;

@ExtendWith(MockitoExtension.class)
class InternalSeatControllerErrorTest {
    @Mock RoomDirectory rooms;
    @Mock SeatAllocations seats;

    @Test
    void nullFailureReasonStillProducesASafeStableErrorBody() throws Exception {
        when(rooms.room("missing")).thenThrow(new ResponseStatusException(HttpStatus.BAD_REQUEST));
        var mvc = MockMvcBuilders.standaloneSetup(new InternalSeatController(rooms, seats)).build();

        mvc.perform(get("/internal/seat/rooms/missing"))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.code").value("M1_INVALID_REQUEST"))
                .andExpect(jsonPath("$.message").isString());
    }
}
