<?php

namespace App\Octane\Tick;

use Illuminate\Support\Facades\Log;

class MonitorMemory
{
    public function handle($sandbox): void
    {
        $memoryUsage = memory_get_usage(true);
        $memoryPeak = memory_get_peak_usage(true);

        // Метрика для Prometheus (через пакет, например spatie/laravel-prometheus)
        if (function_exists('prometheus_gauge_set')) {
            prometheus_gauge_set('octane_worker_memory_bytes', $memoryUsage, ['worker_pid' => (string) getmypid()]);
            prometheus_gauge_set('octane_worker_memory_peak_bytes', $memoryPeak, ['worker_pid' => (string) getmypid()]);
        }

        // Жесткое самоуничтожение при критической утечке (аварийный клапан)
        if ($memoryUsage > 150 * 1024 * 1024) { // 150 MB
            Log::critical('Octane worker self-destruct: memory exceeded 150MB.', ['pid' => getmypid()]);
            // Корректный останов через Octane (он перезапустит воркер)
            $sandbox->terminate();
        }
    }
}
