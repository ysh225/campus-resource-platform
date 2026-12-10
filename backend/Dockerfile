FROM maven:3.9-eclipse-temurin-21 AS build
WORKDIR /src
COPY . .
ARG SERVICE
RUN --mount=type=cache,target=/root/.m2,sharing=locked \
    mvn -B -pl "$SERVICE" -am -DskipTests package && \
    cp "$SERVICE"/target/*-exec.jar /tmp/app.jar && \
    java -Djarmode=tools -jar /tmp/app.jar extract --layers --destination /layers

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /layers/dependencies/ ./
COPY --from=build /layers/spring-boot-loader/ ./
COPY --from=build /layers/snapshot-dependencies/ ./
COPY --from=build /layers/application/ ./
USER 10001:10001
EXPOSE 8080
ENTRYPOINT ["java","-jar","app.jar"]
