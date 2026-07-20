# ==============================================
# Analytics Platform by vovan4a - Docker Image
# Стек: Laravel Octane + FrankenPHP + Kafka + ClickHouse
# Версия: 1.0 (production-ready, multi-stage)
# ==============================================

# ==============================================
# STAGE 1: Builder — сборка расширений
# ==============================================
FROM dunglas/frankenphp:1.12.0-builder-php8.4-alpine AS builder

LABEL maintainer="Analytics Platform"
LABEL description="PHP runtime with optimized extensions for high-load analytics"

# Аргументы сборки
ARG PHP_MEMORY_LIMIT=256M
ARG PHP_MAX_EXECUTION_TIME=60

# ==============================================
# 1. Системные зависимости для сборки
# ==============================================
RUN set -eux; \
    apk add --no-cache --virtual .build-deps \
        autoconf \
        automake \
        make \
        gcc \
        g++ \
        pkgconfig \
        $PHPIZE_DEPS \
    ; \
    apk add --no-cache \
        postgresql-dev \
        libzip-dev \
        librdkafka-dev \
        linux-headers \
        bzip2-dev \
        curl-dev \
        freetype-dev \
        libjpeg-turbo-dev \
        libpng-dev \
        libwebp-dev \
        libxpm-dev \
        libxml2-dev \
        oniguruma-dev \
        readline-dev \
    ;

# ==============================================
# 2. Установка PHP-расширений
# ==============================================
RUN set -eux; \
    install-php-extensions \
        pdo_pgsql \
        pgsql \
        opcache \
        apcu \
        pcntl \
        sockets \
        redis \
        bz2 \
        zlib \
        zip \
        gd \
        mbstring \
        xml \
        simplexml \
        dom \
        bcmath \
        ctype \
        curl \
        fileinfo \
        json \
        tokenizer \
    ; \
    # Kafka (rdkafka) через pecl
    pecl install rdkafka 2>&1 | tail -n 5; \
    docker-php-ext-enable rdkafka; \
    \
    # Очистка
    docker-php-source delete; \
    rm -rf /tmp/pear ~/.pearrc /var/cache/apk/*;

# ==============================================
# 3. JIT и OpCache конфигурация
# ==============================================
RUN set -eux; \
    # JIT Configuration
    { \
        echo '[opcache]'; \
        echo 'opcache.enable=1'; \
        echo 'opcache.enable_cli=1'; \
        echo 'opcache.jit_buffer_size=128M'; \
        echo 'opcache.jit=1255'; \
        echo 'opcache.memory_consumption=256'; \
        echo 'opcache.interned_strings_buffer=32'; \
        echo 'opcache.max_accelerated_files=50000'; \
        echo 'opcache.max_wasted_percentage=10'; \
        echo 'opcache.use_cwd=1'; \
        echo 'opcache.validate_timestamps=0'; \
        echo 'opcache.revalidate_freq=0'; \
        echo 'opcache.file_cache=/tmp/opcache'; \
        echo 'opcache.file_cache_only=0'; \
        echo 'opcache.file_cache_consistency_checks=0'; \
    } > /usr/local/etc/php/conf.d/99-opcache.ini; \
    \
    # APCu Configuration
    { \
        echo '[apcu]'; \
        echo 'apc.enabled=1'; \
        echo 'apc.shm_size=64M'; \
        echo 'apc.ttl=7200'; \
        echo 'apc.enable_cli=1'; \
    } > /usr/local/etc/php/conf.d/99-apcu.ini; \
    \
    # Общие настройки
    { \
        echo '[PHP]'; \
        echo "memory_limit=${PHP_MEMORY_LIMIT}"; \
        echo 'date.timezone=UTC'; \
        echo "max_execution_time=${PHP_MAX_EXECUTION_TIME}"; \
        echo 'max_input_time=60'; \
        echo 'max_input_vars=3000'; \
        echo 'post_max_size=64M'; \
        echo 'upload_max_filesize=64M'; \
        echo 'default_socket_timeout=60'; \
        echo 'error_reporting=E_ALL & ~E_DEPRECATED'; \
        echo 'display_errors=Off'; \
        echo 'log_errors=On'; \
        echo 'error_log=/dev/stderr'; \
    } > /usr/local/etc/php/conf.d/99-custom.ini;

# ==============================================
# STAGE 2: Dependencies — composer и ассеты
# ==============================================
FROM dunglas/frankenphp:1.12.0-php8.4-alpine AS dependencies

# ИСПРАВЛЕНИЕ: копируем расширения И их системные зависимости
COPY --from=builder /usr/local/lib/php/extensions /usr/local/lib/php/extensions
COPY --from=builder /usr/local/etc/php/conf.d /usr/local/etc/php/conf.d

# устанавливаем runtime-зависимости для расширений
RUN set -eux; \
    apk add --no-cache \
        # Для gd (libpng, libjpeg)
        libpng \
        libjpeg-turbo \
        libwebp \
        libxpm \
        freetype \
        libavif \
        # Для zip
        libzip \
        # Для rdkafka
        librdkafka \
        # Для postgresql
        postgresql-client \
        # Для Redis
        redis \
        # Утилиты
        curl \
        fcgi \
        supervisor \
        netcat-openbsd \
        bash \
        ca-certificates \
        tzdata \
    ; \
    # Создаём директории
    mkdir -p /var/log/supervisor /etc/supervisor/conf.d; \
    # Очистка
    rm -rf /var/cache/apk/*;

WORKDIR /app

# Копируем Composer
COPY --from=composer:2.7 /usr/bin/composer /usr/local/bin/composer

# Копируем только composer файлы (для кэширования слоя)
COPY composer.json composer.lock ./

# Устанавливаем зависимости
RUN set -eux; \
    composer install \
        --no-interaction \
        --no-progress \
        --no-scripts \
        --no-autoloader \
        --no-dev \
    ; \
    composer clear-cache; \
    rm -rf /tmp/*;

# ==============================================
# STAGE 3: Assets — фронтенд (если есть)
# ==============================================
#FROM node:20-alpine AS assets
#
#WORKDIR /app
#
#COPY package.json package-lock.json ./
#RUN npm ci --no-audit --no-fund 2>&1 | tail -n 5 || echo "No npm dependencies"
#
#COPY resources/ ./resources/
#COPY vite.config.js tailwind.config.js postcss.config.js ./
#RUN npm run build 2>&1 | tail -n 10 || echo "No build step"

# ==============================================
# STAGE 4: Runtime — финальный образ
# ==============================================
FROM dunglas/frankenphp:1.12.0-php8.4-alpine AS runtime

LABEL maintainer="Analytics Platform"
LABEL description="Production-ready analytics service with Laravel Octane + FrankenPHP"

# === Аргументы ===
ARG APP_ENV=local

LABEL app.environment=${APP_ENV}
LABEL app.php-version=8.4
LABEL app.frankenphp-version=1.12.0

# ==============================================
# 1. Копируем расширения из builder
# ==============================================
COPY --from=builder /usr/local/lib/php/extensions /usr/local/lib/php/extensions
COPY --from=builder /usr/local/etc/php/conf.d /usr/local/etc/php/conf.d

# ==============================================
# 2. Runtime зависимости (те же, что в dependencies)
# ==============================================
RUN set -eux; \
    apk add --no-cache \
        libpng \
        libjpeg-turbo \
        libwebp \
        libxpm \
        freetype \
        libavif \
        libzip \
        librdkafka \
        postgresql-client \
        redis \
        curl \
        fcgi \
        supervisor \
        netcat-openbsd \
        bash \
        ca-certificates \
        tzdata \
    ; \
    # Создаём пользователя www-data
    addgroup -g 82 -S www-data 2>/dev/null || true; \
    adduser -u 82 -D -S -G www-data www-data 2>/dev/null || true; \
    # Создаём директории
    mkdir -p \
        /app \
        /app/storage \
        /app/storage/framework/views \
        /app/storage/framework/cache \
        /app/storage/framework/sessions \
        /app/storage/logs \
        /app/bootstrap/cache \
        /app/public \
        /var/log/supervisor \
        /etc/supervisor/conf.d \
        /var/run \
        /tmp/opcache \
    ; \
   chmod 777 /tmp/opcache; \
   chmod -R 775 /app/storage /app/bootstrap/cache /app/public; \
   chown -R www-data:www-data /app/storage /app/bootstrap/cache /app/public /tmp/opcache; \
   rm -rf /var/cache/apk/* /tmp/*;

# ==============================================
# 3. Копируем Composer
# ==============================================
COPY --from=composer:2.7 /usr/bin/composer /usr/local/bin/composer

# ==============================================
# 4. Копируем зависимости из stage 2
# ==============================================
COPY --from=dependencies --chown=www-data:www-data /app/vendor /app/vendor

# ==============================================
# 5. Копируем фронтенд ассеты (если есть)
# ==============================================
#COPY --from=assets --chown=www-data:www-data /app/public/build /app/public/build 2>/dev/null || true

# ==============================================
# 6. Копируем исходный код приложения
# ==============================================
COPY --chown=www-data:www-data . /app

# ==============================================
# 7. Конфигурационные файлы
# ==============================================
COPY docker/supervisord.conf /etc/supervisor/conf.d/supervisord.conf
COPY docker/start.sh /usr/local/bin/start.sh
COPY Caddyfile /app/Caddyfile

# ==============================================
# 8. Права и подготовка
# ==============================================
RUN set -eux; \
    mkdir -p /tmp/opcache /app/storage /app/bootstrap/cache; \
    chmod +x /usr/local/bin/start.sh; \
    chown -R www-data:www-data \
        /app/storage \
        /app/storage/logs \
        /app/bootstrap/cache \
        /app/public \
        /tmp/opcache \
    ; \
    chmod -R 775 \
        /app/storage \
        /app/storage/logs \
        /app/bootstrap/cache \
        /app/public \
    ; \
    # Storage link
    if [ -d /app/public/storage ]; then \
        rm -rf /app/public/storage; \
    fi; \
    php artisan storage:link --no-interaction 2>/dev/null || true; \
    # Autoloader
    composer dump-autoload --no-interaction --optimize 2>&1 | tail -n 3; \
    rm -rf /tmp/* /var/cache/apk/*;

# ==============================================
# 9. Проверка конфигурации
# ==============================================
RUN set -eux; \
    echo "=== PHP Version ==="; \
    php -v | head -1; \
    echo "=== Loaded Extensions ==="; \
    php -m | sort; \
    echo "=== JIT/OpCache ==="; \
    php -r "echo 'jit=' . ini_get('opcache.jit') . ', buffer=' . ini_get('opcache.jit_buffer_size') . ', memory=' . ini_get('memory_limit') . PHP_EOL;"; \
    echo "=== Composer ==="; \
    composer --version 2>/dev/null; \
    echo "=== Laravel ==="; \
    if [ -f /app/artisan ]; then \
        php artisan --version 2>/dev/null || echo "Not initialized"; \
    fi;

# ==============================================
# 10. Expose порты
# ==============================================
EXPOSE 80 443 2019

# ==============================================
# 11. Healthcheck
# ==============================================
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
    CMD php artisan octane:status --no-interaction 2>/dev/null \
        || curl -sf http://localhost:80/up -o /dev/null \
        || exit 1

# ==============================================
# 12. User
# ==============================================
USER www-data

# ==============================================
# 13. Entrypoint
# ==============================================
CMD ["/usr/local/bin/start.sh"]
