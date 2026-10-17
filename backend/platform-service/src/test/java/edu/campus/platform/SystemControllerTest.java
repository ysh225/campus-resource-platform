package edu.campus.platform;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.WebMvcTest;
import org.springframework.test.web.servlet.MockMvc;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;
@WebMvcTest(SystemController.class)
class SystemControllerTest {
 @Autowired MockMvc mvc;
 @Test void exposesServiceIdentity() throws Exception {
  mvc.perform(get("/api/platform/ping")).andExpect(status().isOk()).andExpect(jsonPath("$.code").value("OK")).andExpect(jsonPath("$.data.service").value("platform-service"));
 }
}
