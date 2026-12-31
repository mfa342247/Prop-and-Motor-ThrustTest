#pragma once

// Optional local overrides (gitignored credentials / bench-specific pins)
#if defined(__has_include)
#if __has_include("config.local.h")
#include "config.local.h"
#endif
#endif

// ---------------------------------------------------------------------------
// Device identity & firmware metadata
// ---------------------------------------------------------------------------
#ifndef DEVICE_ID
#define DEVICE_ID "esp8266-thrust-01"
#endif

#ifndef FW_VERSION
#define FW_VERSION "1.3.0"
#endif

// ---------------------------------------------------------------------------
// HX711 wiring defaults (avoid ESP8266 boot-strap pins GPIO0, GPIO2, GPIO15)
//   DOUT -> GPIO14 (D5 on NodeMCU v2 / Wemos D1 Mini)
//   SCK  -> GPIO12 (D6 on NodeMCU v2 / Wemos D1 Mini)
// ---------------------------------------------------------------------------
#ifndef HX711_DOUT_PIN
#define HX711_DOUT_PIN 14
#endif

#ifndef HX711_SCK_PIN
#define HX711_SCK_PIN 12
#endif

#ifndef HX711_GAIN
#define HX711_GAIN 128
#endif

#ifndef HX711_READY_STALE_MS
#define HX711_READY_STALE_MS 1000UL
#endif

// ---------------------------------------------------------------------------
// Serial transport
// ---------------------------------------------------------------------------
#ifndef SERIAL_BAUD
#define SERIAL_BAUD 115200
#endif

#ifndef ENABLE_SERIAL_STREAM
#define ENABLE_SERIAL_STREAM true
#endif

// ---------------------------------------------------------------------------
// Wi-Fi & Backend transport
// ---------------------------------------------------------------------------
#ifndef WIFI_SSID
#define WIFI_SSID ""
#endif

#ifndef WIFI_PASSWORD
#define WIFI_PASSWORD ""
#endif

#ifndef BACKEND_HOST
#define BACKEND_HOST ""
#endif

#ifndef BACKEND_PORT
#define BACKEND_PORT 8000
#endif

#ifndef BACKEND_WS_PATH
#define BACKEND_WS_PATH "/ws/device"
#endif

#ifndef BACKEND_HTTP_INGEST_PATH
#define BACKEND_HTTP_INGEST_PATH "/api/v1/ingest"
#endif

#ifndef ENABLE_WIFI_STREAM
#define ENABLE_WIFI_STREAM true
#endif

// ---------------------------------------------------------------------------
// ESP8266 SoftAP ("Board's own Wi-Fi") & local WebSocket server
// ---------------------------------------------------------------------------
#ifndef ENABLE_SOFTAP
#define ENABLE_SOFTAP true
#endif

#ifndef SOFTAP_SSID
#define SOFTAP_SSID "ThrustBench-Rig"
#endif

#ifndef SOFTAP_PASSWORD
#define SOFTAP_PASSWORD ""
#endif

#ifndef SOFTAP_WS_PORT
#define SOFTAP_WS_PORT 81
#endif

#ifndef ENABLE_HTTP_FALLBACK
#define ENABLE_HTTP_FALLBACK true
#endif

#ifndef HTTP_BATCH_SIZE
#define HTTP_BATCH_SIZE 10
#endif

#ifndef HTTP_FLUSH_INTERVAL_MS
#define HTTP_FLUSH_INTERVAL_MS 500UL
#endif

#ifndef HTTP_REQUEST_TIMEOUT_MS
#define HTTP_REQUEST_TIMEOUT_MS 500
#endif

#ifndef HTTP_RETRY_BACKOFF_MS
#define HTTP_RETRY_BACKOFF_MS 2000UL
#endif

#ifndef WIFI_CONNECT_TIMEOUT_MS
#define WIFI_CONNECT_TIMEOUT_MS 15000UL
#endif

#ifndef WIFI_RETRY_INTERVAL_MS
#define WIFI_RETRY_INTERVAL_MS 10000UL
#endif

#ifndef WS_RECONNECT_INTERVAL_MS
#define WS_RECONNECT_INTERVAL_MS 5000UL
#endif

// ---------------------------------------------------------------------------
// Calibration, filtering & persistence
// ---------------------------------------------------------------------------
#ifndef DEFAULT_SCALE_FACTOR
#define DEFAULT_SCALE_FACTOR 1.0f
#endif

#ifndef DEFAULT_TARE_SAMPLES
#define DEFAULT_TARE_SAMPLES 20
#endif

#ifndef DEFAULT_CALIBRATE_SAMPLES
#define DEFAULT_CALIBRATE_SAMPLES 20
#endif

#ifndef CALIBRATION_TIMEOUT_MS
#define CALIBRATION_TIMEOUT_MS 10000UL
#endif

// EMA smoothing factor in (0.0, 1.0); 1.0 disables EMA (pure Median3 output).
#ifndef EMA_ALPHA
#define EMA_ALPHA 1.0f
#endif

#ifndef RATE_WINDOW_SIZE
#define RATE_WINDOW_SIZE 16
#endif

#ifndef EEPROM_SIZE
#define EEPROM_SIZE 64
#endif

#ifndef EEPROM_ADDR
#define EEPROM_ADDR 0
#endif

#ifndef CMD_LINE_BUFFER_SIZE
#define CMD_LINE_BUFFER_SIZE 512
#endif
