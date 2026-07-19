<?php

namespace App\Octane\Middleware;

use Closure;
use Illuminate\Container\Container;
use Illuminate\Support\Facades\Auth;
use Illuminate\Support\Facades\Log;
use Illuminate\Support\Facades\Request;

class FlushState
{
    public function handle(Request $request, Closure $next)
    {
        return $next($request);
    }

    /**
     * Вызывается ПОСЛЕ отправки ответа клиенту.
     * Это критически важно для производительности — очистка не замедляет ответ.
     */
    public function terminate($request, $response): void
    {
        $container = Container::getInstance();

        // 1. Сброс Auth: чтобы User из Request не "залип" в памяти воркера
        Auth::forgetGuards();

        // 2. Сброс Scoped Instances: Octane не делает это автоматически для всех
        //    Особенно важно для репозиториев с внутренним состоянием.
        $container->forgetScopedInstances();

        // 3. Очистка глобальных скоупов Eloquent (частый источник багов)
        //    Например, если ты использовал трейт Multitenancy и задал tenantId
        if (method_exists(app('db'), 'clearGlobalScopes')) {
            app('db')->clearGlobalScopes();
        }

        // 4. Сброс специфичных для трейтов свойств
        //    Например, трейт HasRoles от Spatie хранит кеш разрешений
        //    Мы вызываем обобщенный метод, если модель его поддерживает
        $user = $request->user();
        if ($user && method_exists($user, 'flushPermissionCache')) {
            $user->flushPermissionCache();
        }

        // 5. Сброс контекста очередей (Batch, Job ID)
        //    Предотвращает утечку ID задачи в обычные запросы
        if ($container->bound('queue.batch')) {
            $container->instance('queue.batch', null);
        }

        // 6. Очистка HTTP Client (Laravel Http facade)
        //    Сбрасывает макросы и пулы соединений
        app('http')->flushClientCache();

        // 7. Закрытие открытых соединений Kafka Producer (наш случай!)
        //    Мы НЕ создаем новое на каждый запрос, но чистим флаши и транзакции.
        //    Детали реализации — в День 5 (Kafka), но хук здесь.
        if (app()->bound('kafka.producer')) {
            app('kafka.producer')->flush(); // Отправка буфера, если он есть
            app('kafka.producer')->resetTransactions(); // Сброс незавершенных транзакций
        }

        // 8. Мониторинг и логирование аномалий
        $this->checkMemoryLeak();
    }

    private function checkMemoryLeak(): void
    {
        $memoryLimit = 80; // МБ
        $current = round(memory_get_usage(true) / 1024 / 1024, 2);

        if ($current > $memoryLimit) {
            Log::channel('octane_errors')->warning('Potential memory leak detected in worker.', [
                'memory_mb' => $current,
                'worker_pid' => getmypid(),
                'url' => request()->fullUrl(),
            ]);
        }
    }
}
