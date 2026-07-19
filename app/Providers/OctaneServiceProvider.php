<?php

namespace App\Providers;

use Illuminate\Support\ServiceProvider;

class OctaneServiceProvider extends ServiceProvider
{
    public function register(): void {}

    public function boot(): void
    {
        // Слушаем событие остановки воркера (Graceful Shutdown)
        \Laravel\Octane\Facades\Octane::onWorkerStopping(function () {
            $this->gracefulShutdown();
        });
    }

    protected function gracefulShutdown(): void
    {
        $logger = logger()->channel('octane_errors');

        // 1. Флашим (отправляем) буфер событий аналитики в Kafka
        //    За 30 секунд (Docker stop timeout) мы должны успеть.
        if (app()->bound('kafka.producer')) {
            $logger->info('Flushing Kafka producer buffer...');
            $start = microtime(true);

            try {
                // Ждем, пока все сообщения в локальном буфере отправятся
                app('kafka.producer')->flush(25000); // Таймаут 25 сек
                $duration = microtime(true) - $start;
                $logger->info("Kafka producer flushed successfully.", ['duration_sec' => $duration]);
            } catch (\Throwable $e) {
                $logger->error("Failed to flush Kafka producer: " . $e->getMessage());
            }
        }

        // 2. Закрываем соединения Redis (предотвращаем Connection timeout)
        if (app()->bound('redis')) {
            app('redis')->disconnect();
        }

        // 3. Закрываем соединения с Postgres
        if (app()->bound('db')) {
            app('db')->disconnect();
        }

        $logger->info('Graceful shutdown completed for worker PID: ' . getmypid());
    }
}
