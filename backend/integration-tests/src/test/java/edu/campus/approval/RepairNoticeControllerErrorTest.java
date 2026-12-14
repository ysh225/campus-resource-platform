package edu.campus.approval;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyList;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.doThrow;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.put;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

import edu.campus.contract.ApprovalNotices;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.Mock;
import org.mockito.junit.jupiter.MockitoExtension;
import org.springframework.http.HttpStatus;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;
import org.springframework.web.server.ResponseStatusException;

@ExtendWith(MockitoExtension.class)
class RepairNoticeControllerErrorTest {
    @Mock ApprovalNotices notices;

    @Test
    void nullFailureReasonStillProducesASafeStableErrorBody() throws Exception {
        doThrow(new ResponseStatusException(HttpStatus.BAD_REQUEST))
                .when(notices).notifyAffected(anyString(), any(UUID.class), anyString(), anyString(), anyList());
        var mvc = MockMvcBuilders.standaloneSetup(new RepairNoticeController(notices)).build();

        mvc.perform(put("/internal/approval/repair-notices/{ticket}", UUID.randomUUID())
                        .contentType("application/json")
                        .content("""
                                {"roomId":"room-1","reference":"BX-1","department":"CS","applicationIds":[]}
                                """))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.code").value("M2_INTERNAL_REQUEST_REJECTED"))
                .andExpect(jsonPath("$.message").isString());
    }
}
