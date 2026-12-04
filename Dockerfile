# ==============================================================================
# STAGE 1: BUILD APPLICATION
# ==============================================================================
FROM maven:3.10.0-eclipse-temurin-25-alpine AS builder
LABEL maintainer="tyran8x" \
      org.opencontainers.image.authors="tyran8x@gmail.com"

ARG SKIP_TESTS=false
WORKDIR /app

# Copy dependency files first for better caching (settings.xml contains zero plaintext credentials)
COPY settings.xml pom.xml ./

# Copy source code and optional pre-built target jar (pom.xml guarantees COPY succeeds on cold build)
COPY src ./src
COPY pom.xml target* ./target/

# Build application (if not pre-built on host) and extract Spring Boot layers
RUN --mount=type=cache,target=/root/.m2 \
    rm -f target/pom.xml && \
    if ! ls target/*.jar >/dev/null 2>&1; then \
        mvn -B -s settings.xml dependency:go-offline dependency:resolve-plugins && \
        mvn -B -s settings.xml package spring-boot:repackage -DskipTests=${SKIP_TESTS}; \
    fi && \
    JAR_FILE="target/tr-budget-service.jar"; \
    if [ ! -f "$JAR_FILE" ]; then JAR_FILE=$(ls target/*.jar | head -n 1); fi && \
    java -Djarmode=tools -jar "$JAR_FILE" extract --layers --launcher --destination target/extracted

# ==============================================================================
# STAGE 2: RUNTIME IMAGE (Non-Root Alpine)
# ==============================================================================
FROM eclipse-temurin:25-jre-alpine
LABEL maintainer="tyran8x" \
      org.opencontainers.image.authors="tyran8x@gmail.com"

# Environment variables
ENV APP_HOME=/app \
    TZ=Asia/Ho_Chi_Minh \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    LOG_PATH=/opt/logs \
    JPA_DDL_AUTO=validate \
    JAVA_OPTS="-XX:+UseContainerSupport -XX:-UseBASE64Intrinsics -XX:MaxRAMPercentage=75.0 -XX:InitialRAMPercentage=50.0 -XX:+UseG1GC -XX:MaxGCPauseMillis=100 -XX:+UseStringDeduplication -XX:+ExitOnOutOfMemoryError -Dfile.encoding=UTF-8 -Dsun.stdout.encoding=UTF-8 -Dsun.stderr.encoding=UTF-8 -Dstdout.encoding=UTF-8 -Dstderr.encoding=UTF-8"

WORKDIR $APP_HOME

# Create non-root user (UID 1001) and setup directories in single layer
RUN addgroup -g 1001 -S appgroup && \
    adduser -D -u 1001 -G appgroup -h ${APP_HOME} -s /bin/sh appuser && \
    apk add --no-cache curl tzdata && \
    mkdir -p /opt/logs && \
    chown -R appuser:appgroup ${APP_HOME} /opt/logs && \
    chmod 770 /opt/logs

# Copy application layers (order matters for caching)
COPY --from=builder --chown=appuser:appgroup /app/target/extracted/dependencies/ ./
COPY --from=builder --chown=appuser:appgroup /app/target/extracted/spring-boot-loader/ ./
COPY --from=builder --chown=appuser:appgroup /app/target/extracted/snapshot-dependencies/ ./
COPY --from=builder --chown=appuser:appgroup /app/target/extracted/application/ ./

# Expose application port
EXPOSE 8503

# Health check
HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=3 \
    CMD curl -fsS http://localhost:8503/actuator/health || exit 1

# Switch to non-root user
USER appuser

# Start application (exec ensures JVM is PID 1 and handles SIGTERM gracefully)
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS org.springframework.boot.loader.launch.JarLauncher"]
