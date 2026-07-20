<?php

use Illuminate\Support\Facades\Route;

Route::get('/', function () {
    return view('welcome');
});

Route::get('/health', function () {
    return response()->json([
        'status' => 'healthy',
        'timestamp' => now()->toIso8601String(),
        'php_version' => PHP_VERSION,
        'laravel_version' => app()->version(),
    ]);
});

Route::get('/jit-status', function () {
    $status = opcache_get_status();

    return response()->json([
        'opcache_enabled' => $status['opcache_enabled'] ?? false,
        'jit' => $status['jit'] ?? null,
        'jit_full_status' => [
            'enabled' => $status['jit']['enabled'] ?? false,
            'on' => $status['jit']['on'] ?? false,
            'kind' => $status['jit']['kind'] ?? 0,
            'buffer_size' => $status['jit']['buffer_size'] ?? 0,
            'buffer_free' => $status['jit']['buffer_free'] ?? 0,
        ],
        'config' => [
            'jit_buffer_size' => ini_get('opcache.jit_buffer_size'),
            'jit' => ini_get('opcache.jit'),
            'memory_consumption' => ini_get('opcache.memory_consumption'),
        ],
        'php_info' => [
            'php_version' => PHP_VERSION,
            'sapi' => PHP_SAPI,
            'loaded_ini' => php_ini_loaded_file(),
            'scanned_files' => php_ini_scanned_files(),
        ],
    ]);
});

