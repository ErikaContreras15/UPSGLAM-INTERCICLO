# UPSGlam — backend Spring WebFlux (Java 21, Spring Boot 3.5.16)
# Construcción en dos etapas:
#   1) maven + JDK 21: descarga dependencias y compila el .jar
#   2) solo JRE 21: imagen final más liviana, sin Maven ni código fuente
FROM maven:3.9-eclipse-temurin-21 AS compilacion
WORKDIR /src
# Primero solo el pom: si cambia el código, las dependencias quedan en caché
COPY pom.xml .
RUN mvn -B -q dependency:go-offline
COPY src ./src
RUN mvn -B -q package -DskipTests

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=compilacion /src/target/upsglam-backend.jar app.jar
EXPOSE 8080
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
