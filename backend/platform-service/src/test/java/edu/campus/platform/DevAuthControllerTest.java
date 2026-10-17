package edu.campus.platform;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.WebMvcTest;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.web.servlet.MockMvc;
import com.fasterxml.jackson.databind.ObjectMapper;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;
@WebMvcTest(DevAuthController.class)
@ActiveProfiles("dev")
class DevAuthControllerTest {
 @Autowired MockMvc mvc;
 @Autowired ObjectMapper json;
 @Test void rejectsInvalidPassword() throws Exception {
  mvc.perform(post("/api/platform/auth/login").contentType("application/json").content("{\"username\":\"student\",\"password\":\"wrong\"}")).andExpect(status().isUnauthorized());
 }
 @Test void authenticatesAndRevokesToken() throws Exception {
  String body=mvc.perform(post("/api/platform/auth/login").contentType("application/json").content("{\"username\":\"student\",\"password\":\"student-dev\"}")).andExpect(status().isOk()).andReturn().getResponse().getContentAsString();
  String token=json.readTree(body).path("data").path("token").asText();
  mvc.perform(get("/api/platform/auth/me").header("Authorization","Bearer "+token)).andExpect(status().isOk()).andExpect(jsonPath("$.data.username").value("student"));
  mvc.perform(post("/api/platform/auth/logout").header("Authorization","Bearer "+token)).andExpect(status().isOk());
  mvc.perform(get("/api/platform/auth/me").header("Authorization","Bearer "+token)).andExpect(status().isUnauthorized());
 }
 @Test void rejectsMissingToken() throws Exception {
  mvc.perform(get("/api/platform/auth/me")).andExpect(status().isUnauthorized());
 }
}
