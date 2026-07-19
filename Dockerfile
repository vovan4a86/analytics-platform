# ==============================================
# Единая стадия на базе официального FrankenPHP
# ==============================================
FROM dunglas/frankenphp:1.12.0-builder-php8.4-alpine

# Установка системных зависимостей для сборки расширений
RUN apk add --no-cache \
    postgresql-dev \
    libzip-dev \
    librdkafka-dev \
    linux-headers \
    $PHPIZE_DEPS \
    && apk add --no-cache --virtual .build-deps \
       autoconf \
       automake \
       make \
       gcc \
       g++ \
       pkgconfig

# Установка PHP-расширений через встроенный скрипт FrankenPHP
RUN install-php-extensions \
    pdo_pgsql \
    opcache \
    pcntl \
    redis \
    rdkafka

# Удаление сборочных зависимостей
RUN apk del .build-deps \
    && rm -rf /var/cache/apk/* /tmp/*

# Runtime зависимости
RUN apk add --no-cache \
    postgresql-client \
    supervisor \
    curl \
    fcgi

# ==============================================
# JIT Configuration
# ==============================================
RUN echo "opcache.enable=1" > /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.enable_cli=1" >> /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.jit_buffer_size=128M" >> /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.jit=1255" >> /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.memory_consumption=256" >> /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.interned_strings_buffer=32" >> /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.max_accelerated_files=50000" >> /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.validate_timestamps=0" >> /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.revalidate_freq=0" >> /usr/local/etc/php/conf.d/99-jit.ini \
    && echo "opcache.file_cache=/tmp/opcache" >> /usr/local/etc/php/conf.d/99-jit.ini

# Общие настройки PHP
RUN echo "memory_limit=256M" > /usr/local/etc/php/conf.d/99-custom.ini \
    && echo "date.timezone=UTC" >> /usr/local/etc/php/conf.d/99-custom.ini \
    && echo "max_execution_time=60" >> /usr/local/etc/php/conf.d/99-custom.ini

# Создаём директорию для файлового кэша opcache
RUN mkdir -p /tmp/opcache && chmod 777 /tmp/opcache

# ==============================================
# Установка Composer
# ==============================================
COPY --from=composer:latest /usr/bin/composer /usr/local/bin/composer

WORKDIR /app

# ==============================================
# Установка Composer-зависимостей
# ==============================================
COPY composer.json composer.lock ./
RUN composer install \
    --no-dev \
    --no-interaction \
    --optimize-autoloader \
    --no-scripts

# ==============================================
# Копирование кода приложения
# ==============================================
COPY . .

# Оптимизация автозагрузки
RUN composer dump-autoload --optimize --no-dev

# ==============================================
# Настройка прав и директорий
# ==============================================
RUN mkdir -p \
    storage/framework/views \
    storage/framework/cache \
    storage/framework/sessions \
    storage/logs \
    bootstrap/cache \
    /var/log/supervisor \
    && chown -R www-data:www-data /app \
    && chmod -R 775 storage bootstrap/cache /var/log/supervisor /tmp/opcache

# ==============================================
# Конфигурационные файлы
# ==============================================
COPY docker/start.sh /usr/local/bin/start.sh
COPY docker/supervisord.conf /etc/supervisor/conf.d/supervisord.conf
COPY Caddyfile /app/Caddyfile

RUN chmod +x /usr/local/bin/start.sh

# ==============================================
# Проверка, что JIT конфигурация загружена
# ==============================================
RUN php -r "echo 'JIT config test: jit=' . ini_get('opcache.jit') . ', buffer=' . ini_get('opcache.jit_buffer_size') . PHP_EOL;" || true

EXPOSE 80 443 2019

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD curl -f http://localhost:80/up || exit 1

CMD ["/usr/bin/supervisord", "-n", "-c", "/etc/supervisor/conf.d/supervisord.conf"]
