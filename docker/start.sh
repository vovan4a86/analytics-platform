#!/bin/sh
set -e

echo "🚀 Analytics Platform - Initializing..."

# ==============================================
# 1. Установка Composer зависимостей
# ==============================================
if [ ! -d "/app/vendor" ] || [ ! -f "/app/vendor/autoload.php" ]; then
    echo "📦 Installing Composer dependencies..."
    composer install \
        --no-interaction \
        --optimize-autoloader
    echo "   ✅ Dependencies installed"
else
    echo "📦 Composer dependencies already installed"
    if [ -f "/app/composer.lock" ]; then
        LOCK_HASH=$(md5sum /app/composer.lock 2>/dev/null | cut -d' ' -f1 || echo "")
        VENDOR_HASH=$(find /app/vendor -name "*.php" -exec md5sum {} \; 2>/dev/null | md5sum | cut -d' ' -f1 || echo "")

        if [ -f "/tmp/composer_lock_hash" ]; then
            OLD_HASH=$(cat /tmp/composer_lock_hash)
            if [ "$LOCK_HASH" != "$OLD_HASH" ]; then
                echo "   ⚡ composer.lock changed, updating dependencies..."
                composer install --no-interaction --optimize-autoloader
            fi
        fi
        echo "$LOCK_HASH" > /tmp/composer_lock_hash
    fi
fi

# ==============================================
# 2. Инициализация .env файла
# ==============================================
if [ ! -f /app/.env ]; then
    echo "📝 Creating .env file..."

    if [ -f /app/.env.example ]; then
        cp /app/.env.example /app/.env
        echo "   ✅ Copied from .env.example"
    elif [ -f /app/.env.docker ]; then
        cp /app/.env.docker /app/.env
        echo "   ✅ Copied from .env.docker"
    else
        cat > /app/.env << 'ENVEOF'
APP_NAME="Analytics Platform"
APP_ENV=local
APP_DEBUG=true
APP_KEY=
APP_URL=http://localhost

LOG_CHANNEL=stderr
LOG_LEVEL=debug

DB_CONNECTION=pgsql
DB_HOST=postgres
DB_PORT=5432
DB_DATABASE=analytics
DB_USERNAME=admin
DB_PASSWORD=secret

REDIS_HOST=redis
REDIS_PASSWORD=null
REDIS_PORT=6379

QUEUE_CONNECTION=redis

HORIZON_PREFIX=analytics:

KAFKA_BROKERS=kafka:9092

OCTANE_SERVER=frankenphp
OCTANE_HTTPS=false
OCTANE_WORKERS=4
OCTANE_MAX_REQUESTS=1000
ENVEOF
        echo "   ✅ Created default .env"
    fi
fi

# ==============================================
# 3. Генерация APP_KEY
# ==============================================
echo "🔑 Checking application key..."

if grep -q "APP_KEY=$\|APP_KEY=$" /app/.env 2>/dev/null || ! grep -q "APP_KEY=" /app/.env 2>/dev/null; then
    echo "   ⚡ Generating new APP_KEY..."
    php artisan key:generate --force
    echo "   ✅ APP_KEY generated"
else
    CURRENT_KEY=$(grep APP_KEY /app/.env | cut -d= -f2)
    if [ -z "$CURRENT_KEY" ] || [ ${#CURRENT_KEY} -lt 10 ]; then
        echo "   ⚡ Invalid key, regenerating..."
        php artisan key:generate --force
        echo "   ✅ APP_KEY regenerated"
    else
        echo "   ✅ APP_KEY exists"
    fi
fi

# ==============================================
# 4. Установка Octane (если еще не установлен)
# ==============================================
if [ ! -f "/app/config/octane.php" ]; then
    echo "🔥 Installing Laravel Octane..."
    php artisan octane:install --server=frankenphp
    echo "   ✅ Octane installed"
fi

# ==============================================
# 5. Ожидание сервисов
# ==============================================
echo "⏳ Waiting for services..."

echo "   Waiting for PostgreSQL (${DB_HOST:-postgres}:${DB_PORT:-5432})..."
until pg_isready -h "${DB_HOST:-postgres}" -p "${DB_PORT:-5432}" -U "${DB_USERNAME:-admin}" > /dev/null 2>&1; do
    sleep 1
done
echo "   ✅ PostgreSQL ready"

if [ -n "$REDIS_HOST" ]; then
    echo "   Checking Redis (${REDIS_HOST}:${REDIS_PORT:-6379})..."
    if redis-cli -h "$REDIS_HOST" -p "${REDIS_PORT:-6379}" ping > /dev/null 2>&1; then
        echo "   ✅ Redis ready"
    else
        echo "   ⚠️  Redis not available - continuing anyway"
    fi
fi

# ==============================================
# 6. Миграции и кэш
# ==============================================
echo "📦 Running database migrations..."
php artisan migrate --force --no-interaction 2>/dev/null || echo "   ⚠️  No migrations or migration failed"

# Для разработки НЕ кэшируем конфиги
if [ "${APP_ENV}" = "local" ] || [ "${APP_DEBUG}" = "true" ]; then
    echo "⚡ Development mode - clearing caches..."
    php artisan config:clear 2>/dev/null || true
    php artisan route:clear 2>/dev/null || true
    php artisan view:clear 2>/dev/null || true
else
    echo "⚡ Production mode - caching configs..."
    php artisan config:cache 2>/dev/null || true
    php artisan route:cache 2>/dev/null || true
    php artisan view:cache 2>/dev/null || true
fi

# ==============================================
# 7. Информация о системе
# ==============================================
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  🎯 System Information"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "  PHP:      $(php -r 'echo PHP_VERSION;')"
echo "  Laravel:  $(php artisan --version 2>/dev/null || echo 'N/A')"
echo "  SAPI:     $(php -r 'echo PHP_SAPI;')"
echo ""
echo "  JIT Configuration:"
echo "    opcache.enable:    $(php -r 'echo ini_get("opcache.enable");')"
echo "    opcache.enable_cli: $(php -r 'echo ini_get("opcache.enable_cli");')"
echo "    jit_buffer_size:   $(php -r 'echo ini_get("opcache.jit_buffer_size");')"
echo "    jit:               $(php -r 'echo ini_get("opcache.jit");')"
echo ""
echo "  Extensions:"
php -m | grep -E 'redis|rdkafka|pcntl|pdo_pgsql|opcache' | sed 's/^/    - /'
echo ""
echo "  Octane Workers: ${OCTANE_WORKERS:-4}"
echo "  Max Requests:   ${OCTANE_MAX_REQUESTS:-1000}"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# ==============================================
# 8. Запуск Octane
# ==============================================
echo "🔥 Starting Laravel Octane with FrankenPHP..."
echo ""

cd /app
exec php artisan octane:start \
    --server=frankenphp \
    --host=0.0.0.0 \
    --port=80 \
    --admin-port=2019 \
    --workers=${OCTANE_WORKERS:-4} \
    --max-requests=${OCTANE_MAX_REQUESTS:-1000}
