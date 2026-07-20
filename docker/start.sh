#!/bin/sh
# ==============================================
# Analytics Platform - Entry Point
# Стек: Laravel Octane + FrankenPHP + Kafka + ClickHouse
# Версия: 2.0 (production-ready)
# ==============================================

set -e
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  🚀 Analytics Platform - Initializing..."
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo ""

# ==============================================
# 0. Graceful Shutdown — перехват сигналов
# ==============================================
cleanup() {
  echo ""
    echo "🛑 Received shutdown signal..."

    # Останавливаем Octane gracefully (проверяем процесс)
    if pgrep -f "php artisan octane:start" > /dev/null 2>&1; then
        echo "   Stopping Octane..."
        php artisan octane:stop --no-interaction 2>/dev/null || true
        sleep 2
        echo "   ✅ Octane stopped"
    fi

    echo "✅ Graceful shutdown complete"
    exit 0
}

trap cleanup SIGTERM SIGINT SIGQUIT

# ==============================================
# 1. Composer зависимости — с умным кэшированием
# ==============================================
install_dependencies() {
    echo "📦 Checking Composer dependencies..."

    # Флаг, что мы уже установили зависимости
    INIT_FLAG="/tmp/.composer_initialized"
    LOCK_HASH_FILE="/tmp/.composer_lock_hash"

    # Первичная установка
    if [ ! -f "$INIT_FLAG" ] || [ ! -f "/app/vendor/autoload.php" ]; then
        echo "   Installing Composer dependencies..."
        composer install \
            --no-interaction \
            --optimize-autoloader \
            --no-progress 2>&1 | tail -n 5

        if [ $? -eq 0 ]; then
            touch "$INIT_FLAG"
            echo "   ✅ Dependencies installed"
        else
            echo "   ❌ Composer install failed"
            exit 1
        fi
    else
        # Проверяем, не изменился ли composer.lock
        if [ -f "/app/composer.lock" ]; then
            CURRENT_HASH=$(md5sum /app/composer.lock | cut -d' ' -f1)
            OLD_HASH=$(cat "$LOCK_HASH_FILE" 2>/dev/null || echo "")

            if [ "$CURRENT_HASH" != "$OLD_HASH" ]; then
                echo "   ⚡ composer.lock changed, updating..."
                composer install --no-interaction --optimize-autoloader --no-progress 2>&1 | tail -n 5

                if [ $? -eq 0 ]; then
                    echo "$CURRENT_HASH" > "$LOCK_HASH_FILE"
                    echo "   ✅ Dependencies updated"
                fi
            else
                echo "   ✅ Composer dependencies up to date"
            fi
        fi
    fi
}

# ==============================================
# 2. .env файл — создание из шаблона
# ==============================================
setup_env() {
    echo "📝 Checking .env file..."

    if [ ! -f /app/.env ]; then
        # Пробуем различные источники
        if [ -f /app/.env.docker ]; then
            cp /app/.env.docker /app/.env
            echo "   ✅ Created from .env.docker"
        elif [ -f /app/.env.example ]; then
            cp /app/.env.example /app/.env
            echo "   ✅ Created from .env.example"
        else
            # Создаём минимальный .env
            cat > /app/.env << 'ENVEOF'
APP_NAME="Analytics Platform"
APP_ENV=${APP_ENV:-local}
APP_DEBUG=${APP_DEBUG:-true}
APP_KEY=
APP_URL=http://localhost

LOG_CHANNEL=stderr
LOG_LEVEL=${LOG_LEVEL:-debug}

DB_CONNECTION=pgsql
DB_HOST=${DB_HOST:-postgres}
DB_PORT=${DB_PORT:-5432}
DB_DATABASE=${DB_DATABASE:-analytics}
DB_USERNAME=${DB_USERNAME:-admin}
DB_PASSWORD=${DB_PASSWORD:-secret}

REDIS_HOST=${REDIS_HOST:-redis}
REDIS_PASSWORD=${REDIS_PASSWORD:-null}
REDIS_PORT=${REDIS_PORT:-6379}

QUEUE_CONNECTION=redis
HORIZON_PREFIX=analytics:

KAFKA_BROKERS=${KAFKA_BROKERS:-kafka:9092}
CLICKHOUSE_HOST=${CLICKHOUSE_HOST:-clickhouse}
CLICKHOUSE_PORT=${CLICKHOUSE_PORT:-8123}

OCTANE_SERVER=frankenphp
OCTANE_HTTPS=false
OCTANE_WORKERS=${OCTANE_WORKERS:-4}
OCTANE_MAX_REQUESTS=${OCTANE_MAX_REQUESTS:-1000}
ENVEOF
            echo "   ✅ Created minimal .env from defaults"
        fi
    else
        echo "   ✅ .env file exists"
    fi

    # Подставляем переменные окружения в .env
    # (если они заданы в docker-compose, они переопределяют)
#    if [ -f /app/.env ]; then
#        # Обновляем только если переменные явно заданы
#        [ -n "$APP_ENV" ] && sed -i "s/APP_ENV=.*/APP_ENV=$APP_ENV/" /app/.env
#        [ -n "$APP_DEBUG" ] && sed -i "s/APP_DEBUG=.*/APP_DEBUG=$APP_DEBUG/" /app/.env
#        [ -n "$DB_HOST" ] && sed -i "s/DB_HOST=.*/DB_HOST=$DB_HOST/" /app/.env
#        [ -n "$DB_PORT" ] && sed -i "s/DB_PORT=.*/DB_PORT=$DB_PORT/" /app/.env
#        [ -n "$KAFKA_BROKERS" ] && sed -i "s|KAFKA_BROKERS=.*|KAFKA_BROKERS=$KAFKA_BROKERS|" /app/.env
#    fi
}

# ==============================================
# 3. APP_KEY — генерация и валидация
# ==============================================
setup_key() {
    echo "🔑 Checking application key..."

    # Проверяем, что APP_KEY валидный (base64:... длиной 44 символа)
    if grep -q "^APP_KEY=base64:" /app/.env 2>/dev/null; then
        CURRENT_KEY=$(grep "^APP_KEY=" /app/.env | cut -d= -f2)
        KEY_LENGTH=${#CURRENT_KEY}

        # Базовая проверка: ключ должен быть длиннее 20 символов
        if [ "$KEY_LENGTH" -gt 20 ]; then
            echo "   ✅ APP_KEY exists and looks valid"
            return 0
        fi
    fi

    # Генерируем новый ключ
    echo "   ⚡ Generating new APP_KEY..."
    php artisan key:generate --force --no-interaction 2>&1 | tail -n 1

    if [ $? -eq 0 ]; then
        echo "   ✅ APP_KEY generated"
    else
        echo "   ❌ Failed to generate APP_KEY"
        exit 1
    fi
}

# ==============================================
# 4. Octane конфигурация
# ==============================================
setup_octane() {
    echo "🔥 Checking Octane configuration..."

    if [ ! -f "/app/config/octane.php" ]; then
        echo "   Installing Laravel Octane..."
        php artisan octane:install --server=frankenphp --no-interaction 2>&1 | tail -n 3
        echo "   ✅ Octane installed"
    else
        # Проверяем, что конфиг использует FrankenPHP
        if grep -q "frankenphp" /app/config/octane.php 2>/dev/null; then
            echo "   ✅ Octane configured with FrankenPHP"
        else
            echo "   ⚠️  Octane config may need update for FrankenPHP"
        fi
    fi
}

# ==============================================
# 5. Ожидание сервисов — параллельно с таймаутом
# ==============================================
wait_for_services() {
    echo "⏳ Waiting for required services..."

    # Таймаут для каждого сервиса (секунд)
    TIMEOUT=60

    # Запускаем проверки параллельно
    (
        echo "   Waiting for PostgreSQL..."
        START_TIME=$(date +%s)
        until pg_isready -h "${DB_HOST:-postgres}" -p "${DB_PORT:-5432}" -U "${DB_USERNAME:-admin}" > /dev/null 2>&1; do
            CURRENT_TIME=$(date +%s)
            ELAPSED=$((CURRENT_TIME - START_TIME))
            if [ "$ELAPSED" -gt "$TIMEOUT" ]; then
                echo "   ❌ PostgreSQL timeout after ${TIMEOUT}s"
                exit 1
            fi
            sleep 1
        done
        echo "   ✅ PostgreSQL ready"
    ) &
    PG_PID=$!

    (
        echo "   Waiting for Redis..."
        START_TIME=$(date +%s)
        until redis-cli -h "${REDIS_HOST:-redis}" -p "${REDIS_PORT:-6379}" ping > /dev/null 2>&1; do
            CURRENT_TIME=$(date +%s)
            ELAPSED=$((CURRENT_TIME - START_TIME))
            if [ "$ELAPSED" -gt "$TIMEOUT" ]; then
                echo "   ⚠️  Redis timeout — continuing without it"
                exit 0  # Redis не критичен для старта
            fi
            sleep 1
        done
        echo "   ✅ Redis ready"
    ) &
    REDIS_PID=$!

    # ClickHouse:
   (
       echo "   Waiting for ClickHouse..."
       START_TIME=$(date +%s)
       TIMEOUT=60

       until wget --no-verbose --tries=1 --spider "http://${CLICKHOUSE_HOST:-clickhouse}:${CLICKHOUSE_PORT:-8123}/ping" 2>/dev/null; do
           CURRENT_TIME=$(date +%s)
           ELAPSED=$((CURRENT_TIME - START_TIME))
           if [ "$ELAPSED" -gt "$TIMEOUT" ]; then
               echo "   ⚠️  ClickHouse not ready after ${TIMEOUT}s, continuing..."
               exit 0
           fi
           sleep 2
       done
       echo "   ✅ ClickHouse ready"
   ) &
    CLICKHOUSE_PID=$!

    (
        echo "   Waiting for Kafka..."
        START_TIME=$(date +%s)
        until nc -z "${KAFKA_HOST:-kafka}" "${KAFKA_PORT:-9092}" > /dev/null 2>&1; do
            CURRENT_TIME=$(date +%s)
            ELAPSED=$((CURRENT_TIME - START_TIME))
            if [ "$ELAPSED" -gt "$TIMEOUT" ]; then
                echo "   ⚠️  Kafka timeout — continuing without it"
                exit 0
            fi
            sleep 2
        done
        echo "   ✅ Kafka ready"
    ) &
    KAFKA_PID=$!

    # Ждём завершения всех проверок
    wait $PG_PID $REDIS_PID $CLICKHOUSE_PID $KAFKA_PID 2>/dev/null

    echo "   ✅ Service readiness checks complete"
}

# ==============================================
# 6. Миграции и кэширование
# ==============================================
run_migrations() {
    echo "📦 Running database migrations..."

    # Проверяем, есть ли непроведённые миграции
    PENDING=$(php artisan migrate:status --no-interaction 2>/dev/null | grep -c " N" || true)

    if [ "$PENDING" -gt 0 ]; then
        echo "   Found $PENDING pending migration(s)"
        php artisan migrate --force --no-interaction 2>&1 | tail -n 10 || {
            echo "   ⚠️  Migration failed (might be first run)"
        }
        echo "   ✅ Migrations applied"
    else
        echo "   ✅ No pending migrations"
    fi
}

cache_clear() {
    echo "⚡ Managing cache..."

    if [ "${APP_ENV:-local}" = "production" ]; then
        echo "   Production mode: caching..."
        php artisan config:cache --no-interaction 2>/dev/null || true
        php artisan route:cache --no-interaction 2>/dev/null || true
        php artisan view:cache --no-interaction 2>/dev/null || true
        echo "   ✅ Configuration cached"
    else
        echo "   Development mode: clearing caches..."
        php artisan config:clear --no-interaction 2>/dev/null || true
        php artisan route:clear --no-interaction 2>/dev/null || true
        php artisan view:clear --no-interaction 2>/dev/null || true
        echo "   ✅ Caches cleared for development"
    fi
}

# ==============================================
# 7. Системная информация
# ==============================================
show_info() {
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "  🎯 System Information"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    # PHP
    echo "  PHP:      $(php -r 'echo PHP_VERSION;')"
    echo "  SAPI:     $(php -r 'echo PHP_SAPI;')"
    echo "  Memory:   $(php -r 'echo ini_get("memory_limit");')"

    # Laravel
    LARAVEL_VERSION=$(php artisan --version 2>/dev/null | grep -o 'Laravel Framework \K[^ ]+' || echo "N/A")
    echo "  Laravel:  ${LARAVEL_VERSION}"

    # JIT
    echo ""
    echo "  JIT Configuration:"
    echo "    opcache.enable:       $(php -r 'echo ini_get("opcache.enable");')"
    echo "    jit_buffer_size:      $(php -r 'echo ini_get("opcache.jit_buffer_size");')"
    echo "    jit:                  $(php -r 'echo ini_get("opcache.jit");')"

    # Extensions
    echo ""
    echo "  Extensions:"
    for ext in redis rdkafka pcntl pdo_pgsql; do
        if php -m | grep -q "$ext"; then
            echo "    ✅ $ext"
        else
            echo "    ❌ $ext"
        fi
    done

    # Opcache проверяем отдельно
    echo "    📦 opcache (Zend): $(php -r 'echo extension_loaded("Zend OPcache") ? "✅ loaded" : "❌ not loaded";')"
    echo "    📦 opcace (CLI): $(php -r 'echo ini_get("opcache.enable_cli") ? "✅ enabled for CLI" : "⚠️  disabled (OK for CLI)";')"

    # Opcache status (детально)
    echo ""
    echo "  Opcache Configuration:"
    echo "    Loaded:              $(php -r 'echo extension_loaded("Zend OPcache") ? "✅ Yes" : "❌ No";')"
    echo "    enable_cli:          $(php -r 'echo ini_get("opcache.enable_cli");')"
    echo "    enable:              $(php -r 'echo ini_get("opcache.enable");')"
    echo "    JIT buffer size:     $(php -r 'echo ini_get("opcache.jit_buffer_size");')"
    echo "    JIT enabled:         $(php -r 'echo ini_get("opcache.jit");')"

    # Octane
    echo ""
    echo "  Octane Workers: ${OCTANE_WORKERS:-4}"
    echo "  Max Requests:   ${OCTANE_MAX_REQUESTS:-1000}"

    # Services status
    echo ""
    echo "  Services:"

    # PostgreSQL
    if pg_isready -h "${DB_HOST:-postgres}" -p "${DB_PORT:-5432}" -U "${DB_USERNAME:-admin}" > /dev/null 2>&1; then
        echo "    ✅ PostgreSQL"
    else
        echo "    ❌ PostgreSQL"
    fi

    # Redis
    if redis-cli -h "${REDIS_HOST:-redis}" -p "${REDIS_PORT:-6379}" ping > /dev/null 2>&1; then
        echo "    ✅ Redis"
    else
        echo "    ⚠️  Redis"
    fi

    # ClickHouse
    CLICKHOUSE_URL="http://${CLICKHOUSE_HOST:-clickhouse}:${CLICKHOUSE_PORT:-8123}/"
    if curl -s "$CLICKHOUSE_URL" > /dev/null 2>&1; then
        echo "    ✅ ClickHouse"
    else
        echo "    ⚠️  ClickHouse"
    fi

    # Kafka
    if nc -z "${KAFKA_HOST:-kafka}" "${KAFKA_PORT:-9092}" > /dev/null 2>&1; then
        echo "    ✅ Kafka"
    else
        echo "    ⚠️  Kafka"
    fi

    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
}

# ==============================================
# 8. Запуск Octane
# ==============================================
start_octane() {
 echo "🔥 Starting Laravel Octane with FrankenPHP..."
    echo ""

    # Проверяем через процесс, а не через octane:status
    if pgrep -f "php artisan octane:start" > /dev/null 2>&1; then
        echo "   ⚠️  Octane already running. Stopping first..."
        php artisan octane:stop --no-interaction 2>/dev/null || true
        sleep 2
    fi

    cd /app

    # Запускаем Octane
    exec php artisan octane:start \
        --server=frankenphp \
        --host=0.0.0.0 \
        --port=80 \
        --admin-port=2019 \
        --workers="${OCTANE_WORKERS:-4}" \
        --max-requests="${OCTANE_MAX_REQUESTS:-1000}" \
        --log-level="${APP_LOG_LEVEL:-info}"
}

# ==============================================
# MAIN — последовательность запуска
# ==============================================
main() {
    install_dependencies
    setup_env
    setup_key
    setup_octane
    wait_for_services
    run_migrations
    cache_clear
    show_info
    start_octane
}

# Запускаем
main "$@"
