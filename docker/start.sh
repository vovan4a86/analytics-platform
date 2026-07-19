#!/bin/sh
set -e

echo "🚀 Analytics Platform - Initializing..."

# ==============================================
# 1. Инициализация .env файла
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
ENVEOF
        echo "   ✅ Created default .env"
    fi
else
    echo "📝 .env file already exists"
fi

# ==============================================
# 2. Генерация APP_KEY
# ==============================================
echo "🔑 Checking application key..."

if grep -q "APP_KEY=$\|APP_KEY=$" /app/.env || ! grep -q "APP_KEY=" /app/.env; then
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
# 3. Ожидание сервисов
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
# 4. Миграции и кэш
# ==============================================
echo "📦 Running database migrations..."
php artisan migrate --force --no-interaction 2>/dev/null || echo "   ⚠️  No migrations or migration failed"

echo "⚡ Optimizing Laravel..."
php artisan config:clear 2>/dev/null || true
php artisan config:cache 2>/dev/null || true
php artisan route:cache 2>/dev/null || true
php artisan view:cache 2>/dev/null || true

# ==============================================
# 5. Информация о системе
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
echo "    memory_consumption: $(php -r 'echo ini_get("opcache.memory_consumption");')"
echo ""
echo "  Extensions:"
php -m | grep -E 'redis|rdkafka|pcntl|pdo_pgsql|opcache' | sed 's/^/    - /'
echo ""
echo "  Workers:  ${OCTANE_WORKERS:-4}"
echo "  Config:   $(php -r 'echo php_ini_loaded_file();')"
echo "  Scan dir: $(php -r 'echo php_ini_scanned_files();')"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

# ==============================================
# 6. Запуск FrankenPHP (JIT уже настроен через conf.d)
# ==============================================
echo "🔥 Starting FrankenPHP with JIT enabled..."
echo ""

cd /app
exec frankenphp run --config /app/Caddyfile
