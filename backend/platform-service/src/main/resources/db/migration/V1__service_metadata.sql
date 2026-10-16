CREATE TABLE service_metadata (
  id BIGINT PRIMARY KEY,
  service_name VARCHAR(64) NOT NULL,
  schema_version INT NOT NULL
);
INSERT INTO service_metadata (id, service_name, schema_version) VALUES (1, 'platform-service', 1);
