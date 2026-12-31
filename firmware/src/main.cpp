#include <Arduino.h>
#include <EEPROM.h>
#include <ESP8266HTTPClient.h>
#include <ESP8266WiFi.h>
#include <HX711.h>
#include <WebSocketsClient.h>
#include <WebSocketsServer.h>
#include <WiFiClient.h>

#include <cmath>
#include <cstdio>
#include <cstring>

#include "config.h"
#include "thrust_core.h"

namespace {

enum class Transport {
    SerialPort,
    Wifi,
    WifiAp,
};

enum class WifiState {
    Disabled,
    Idle,
    Connecting,
    Connected,
};

enum class PendingOpKind {
    None,
    Tare,
    Calibrate,
};

struct PendingOp {
    PendingOpKind kind = PendingOpKind::None;
    Transport source = Transport::SerialPort;
    uint8_t client_num = 0;
    uint16_t target_samples = 0;
    uint16_t collected = 0;
    int64_t sum_raw = 0;
    double known_weight_g = 0.0;
    uint32_t started_ms = 0;
    uint32_t timeout_ms = CALIBRATION_TIMEOUT_MS;
};

// Constants from config.h
constexpr const char* kDeviceId = DEVICE_ID;
constexpr const char* kFwVersion = FW_VERSION;
constexpr const char* kWifiSsid = WIFI_SSID;
constexpr const char* kWifiPassword = WIFI_PASSWORD;
constexpr const char* kBackendHost = BACKEND_HOST;
constexpr const char* kBackendWsPath = BACKEND_WS_PATH;
constexpr const char* kBackendHttpIngestPath = BACKEND_HTTP_INGEST_PATH;

constexpr size_t kJsonLineBufferSize = 384u;
constexpr size_t kHttpBatchCapacity = (HTTP_BATCH_SIZE > 0) ? static_cast<size_t>(HTTP_BATCH_SIZE) : 1u;
constexpr size_t kHttpBodyBufferSize = kHttpBatchCapacity * 224u + 128u;
constexpr size_t kUrlBufferSize = 192u;

// Hardware & protocol state
HX711 g_scale;
WebSocketsClient g_ws_client;
WebSocketsServer g_ws_server(SOFTAP_WS_PORT);
thrust_core::Median3Filter g_filter(EMA_ALPHA);
thrust_core::ThrustCalibrator g_calibrator;
thrust_core::RateEstimator g_rate_estimator(RATE_WINDOW_SIZE);

WifiState g_wifi_state = WifiState::Disabled;
bool g_ws_initialized = false;
bool g_ws_connected = false;
bool g_softap_active = false;
uint32_t g_wifi_attempt_ms = 0;

uint32_t g_seq = 0;
uint32_t g_last_hx711_ready_ms = 0;
bool g_hx711_seen_ready = false;

PendingOp g_pending_op;

char g_serial_cmd_buf[CMD_LINE_BUFFER_SIZE]{};
size_t g_serial_cmd_len = 0;
bool g_serial_cmd_overflow = false;

char g_tx_buf[kJsonLineBufferSize]{};

// Ring buffer for HTTP fallback batching
thrust_core::SampleMessage g_http_queue[kHttpBatchCapacity]{};
size_t g_http_queue_head = 0;   // oldest element index
size_t g_http_queue_count = 0;
uint32_t g_last_http_flush_ms = 0;
uint32_t g_last_http_attempt_ms = 0;
uint32_t g_http_backoff_ms = 0;
char g_http_body[kHttpBodyBufferSize]{};

bool is_wifi_configured() {
    return ENABLE_WIFI_STREAM && (kWifiSsid[0] != '\0');
}

bool is_backend_configured() {
    return is_wifi_configured() && (kBackendHost[0] != '\0');
}

bool is_hx711_ready(uint32_t now_ms) {
    if (g_scale.is_ready()) {
        return true;
    }
    return g_hx711_seen_ready && (static_cast<uint32_t>(now_ms - g_last_hx711_ready_ms) <= HX711_READY_STALE_MS);
}

void emit_json_line(const char* json, size_t len, Transport target, uint8_t client_num = 0) {
    if (json == nullptr || len == 0) {
        return;
    }
    if (target == Transport::SerialPort) {
        Serial.write(reinterpret_cast<const uint8_t*>(json), len);
        Serial.write('\n');
    } else if (target == Transport::Wifi) {
        if (g_ws_connected) {
            g_ws_client.sendTXT(const_cast<char*>(json), len);
        }
    } else if (target == Transport::WifiAp) {
        if (g_softap_active) {
            g_ws_server.sendTXT(client_num, const_cast<char*>(json), len);
        }
    }
}

void send_status(Transport target, uint8_t client_num = 0) {
    const uint32_t now_ms = millis();
    thrust_core::StatusMessage status;
    status.device_id = kDeviceId;
    status.fw_version = kFwVersion;
    status.offset = g_calibrator.offset();
    status.scale_factor = g_calibrator.scale_factor();
    status.tared = g_calibrator.tared();
    status.hx711_ready = is_hx711_ready(now_ms);
    if (target == Transport::Wifi) {
        status.transport = "wifi";
        status.has_rssi = true;
        status.rssi = static_cast<int32_t>(WiFi.RSSI());
    } else if (target == Transport::WifiAp) {
        status.transport = "wifi_ap";
        status.has_rssi = false;
    } else {
        status.transport = "serial";
        status.has_rssi = false;
    }

    const size_t len = thrust_core::serialize_status_json(status, g_tx_buf, sizeof(g_tx_buf));
    emit_json_line(g_tx_buf, len, target, client_num);
}

void send_ack(Transport target,
              const char* cmd,
              bool ok,
              const char* message,
              bool include_calibration = false,
              bool include_device_ms = false,
              uint32_t device_ms = 0,
              uint8_t client_num = 0) {
    thrust_core::AckMessage ack;
    ack.device_id = kDeviceId;
    ack.cmd = (cmd != nullptr) ? cmd : "unknown";
    ack.ok = ok;
    ack.has_calibration = include_calibration;
    if (include_calibration) {
        ack.offset = g_calibrator.offset();
        ack.scale_factor = g_calibrator.scale_factor();
    }
    ack.has_device_ms = include_device_ms;
    ack.device_ms = device_ms;
    ack.message = (message != nullptr) ? message : "";

    const size_t len = thrust_core::serialize_ack_json(ack, g_tx_buf, sizeof(g_tx_buf));
    emit_json_line(g_tx_buf, len, target, client_num);
}

void load_calibration_from_eeprom() {
    uint8_t raw[thrust_core::kCalibrationSerializedSize]{};
    for (size_t i = 0; i < sizeof(raw); ++i) {
        raw[i] = EEPROM.read(static_cast<int>(EEPROM_ADDR + i));
    }

    thrust_core::CalibrationData loaded{};
    if (thrust_core::deserialize_calibration(raw, loaded) && g_calibrator.load_data(loaded)) {
        return;
    }

    // Fall back to safe uncalibrated defaults.
    g_calibrator.set_calibration(0, DEFAULT_SCALE_FACTOR, false);
}

bool save_calibration_to_eeprom() {
    const thrust_core::CalibrationData data = g_calibrator.to_data();
    uint8_t raw[thrust_core::kCalibrationSerializedSize]{};
    thrust_core::serialize_calibration(data, raw);
    for (size_t i = 0; i < sizeof(raw); ++i) {
        EEPROM.write(static_cast<int>(EEPROM_ADDR + i), raw[i]);
    }
    return EEPROM.commit();
}

void handle_command_json(const char* json, size_t len, Transport source, uint8_t client_num = 0) {
    const thrust_core::ParsedCommand cmd = thrust_core::parse_command_json(json, len);
    switch (cmd.type) {
        case thrust_core::CommandType::Ping:
            send_ack(source, "ping", true, "pong", false, true, millis(), client_num);
            return;

        case thrust_core::CommandType::GetStatus:
            send_status(source, client_num);
            return;

        case thrust_core::CommandType::SetCalibration: {
            if (!g_calibrator.set_calibration(cmd.offset, cmd.scale_factor, true)) {
                send_ack(source,
                         "set_calibration",
                         false,
                         "Invalid scale_factor (must be finite and non-zero)",
                         true,
                         false,
                         0,
                         client_num);
                return;
            }
            if (cmd.save) {
                if (!save_calibration_to_eeprom()) {
                    send_ack(source,
                             "set_calibration",
                             false,
                             "Calibration applied in RAM, but EEPROM commit failed",
                             true,
                             false,
                             0,
                             client_num);
                    return;
                }
                send_ack(source,
                         "set_calibration",
                         true,
                         "Calibration updated and saved",
                         true,
                         false,
                         0,
                         client_num);
            } else {
                send_ack(source,
                         "set_calibration",
                         true,
                         "Calibration updated (not saved)",
                         true,
                         false,
                         0,
                         client_num);
            }
            return;
        }

        case thrust_core::CommandType::Tare: {
            if (g_pending_op.kind != PendingOpKind::None) {
                send_ack(source, "tare", false, "Another operation is already in progress", false, false, 0, client_num);
                return;
            }
            g_pending_op = PendingOp{};
            g_pending_op.kind = PendingOpKind::Tare;
            g_pending_op.source = source;
            g_pending_op.client_num = client_num;
            g_pending_op.target_samples = cmd.samples;
            g_pending_op.started_ms = millis();
            g_pending_op.timeout_ms = CALIBRATION_TIMEOUT_MS;
            return;
        }

        case thrust_core::CommandType::Calibrate: {
            if (g_pending_op.kind != PendingOpKind::None) {
                send_ack(source, "calibrate", false, "Another operation is already in progress", false, false, 0, client_num);
                return;
            }
            g_pending_op = PendingOp{};
            g_pending_op.kind = PendingOpKind::Calibrate;
            g_pending_op.source = source;
            g_pending_op.client_num = client_num;
            g_pending_op.target_samples = cmd.samples;
            g_pending_op.known_weight_g = cmd.known_weight_g;
            g_pending_op.started_ms = millis();
            g_pending_op.timeout_ms = CALIBRATION_TIMEOUT_MS;
            return;
        }

        case thrust_core::CommandType::Invalid:
        default: {
            const char* cmd_name = cmd.raw_cmd.empty() ? "unknown" : cmd.raw_cmd.c_str();
            const char* err_msg = cmd.error.empty() ? "Invalid command" : cmd.error.c_str();
            send_ack(source, cmd_name, false, err_msg, false, false, 0, client_num);
            return;
        }
    }
}

void poll_serial_commands() {
    while (Serial.available() > 0) {
        const int ch = Serial.read();
        if (ch < 0) {
            break;
        }
        if (ch == '\r') {
            continue;
        }
        if (ch == '\n') {
            if (g_serial_cmd_overflow) {
                g_serial_cmd_overflow = false;
                g_serial_cmd_len = 0;
                send_ack(Transport::SerialPort, "unknown", false, "Command line too long");
                continue;
            }
            g_serial_cmd_buf[g_serial_cmd_len] = '\0';
            // Skip blank lines.
            size_t start = 0;
            while (start < g_serial_cmd_len &&
                   (g_serial_cmd_buf[start] == ' ' || g_serial_cmd_buf[start] == '\t')) {
                ++start;
            }
            if (start < g_serial_cmd_len) {
                handle_command_json(g_serial_cmd_buf + start,
                                    g_serial_cmd_len - start,
                                    Transport::SerialPort);
            }
            g_serial_cmd_len = 0;
            continue;
        }

        if (g_serial_cmd_overflow) {
            continue;
        }
        if (g_serial_cmd_len + 1u >= sizeof(g_serial_cmd_buf)) {
            g_serial_cmd_overflow = true;
            continue;
        }
        g_serial_cmd_buf[g_serial_cmd_len++] = static_cast<char>(ch);
    }
}

void clear_http_queue() {
    g_http_queue_head = 0;
    g_http_queue_count = 0;
}

void enqueue_http_sample(const thrust_core::SampleMessage& sample) {
    if (g_http_queue_count < kHttpBatchCapacity) {
        const size_t tail = (g_http_queue_head + g_http_queue_count) % kHttpBatchCapacity;
        g_http_queue[tail] = sample;
        ++g_http_queue_count;
    } else {
        // Overwrite oldest sample so the buffer retains the freshest readings.
        g_http_queue[g_http_queue_head] = sample;
        g_http_queue_head = (g_http_queue_head + 1u) % kHttpBatchCapacity;
    }
}

void flush_http_queue(uint32_t now_ms) {
    if (!ENABLE_HTTP_FALLBACK || g_ws_connected || !is_backend_configured()) {
        return;
    }
    if (g_wifi_state != WifiState::Connected || g_http_queue_count == 0) {
        return;
    }
    const bool batch_full = (g_http_queue_count >= kHttpBatchCapacity);
    const bool interval_elapsed =
        (static_cast<uint32_t>(now_ms - g_last_http_flush_ms) >= HTTP_FLUSH_INTERVAL_MS);
    if (!batch_full && !interval_elapsed) {
        return;
    }
    if (g_http_backoff_ms > 0 &&
        static_cast<uint32_t>(now_ms - g_last_http_attempt_ms) < g_http_backoff_ms) {
        return;
    }

    thrust_core::SampleMessage linear[kHttpBatchCapacity]{};
    const size_t count = g_http_queue_count;
    for (size_t i = 0; i < count; ++i) {
        linear[i] = g_http_queue[(g_http_queue_head + i) % kHttpBatchCapacity];
    }

    const size_t body_len = thrust_core::serialize_http_ingest_json(
        kDeviceId, linear, count, g_http_body, sizeof(g_http_body));
    if (body_len == 0) {
        clear_http_queue();
        return;
    }

    char url[kUrlBufferSize]{};
    const int url_len = std::snprintf(
        url, sizeof(url), "http://%s:%d%s", kBackendHost, static_cast<int>(BACKEND_PORT), kBackendHttpIngestPath);
    if (url_len <= 0 || static_cast<size_t>(url_len) >= sizeof(url)) {
        g_http_backoff_ms = HTTP_RETRY_BACKOFF_MS;
        g_last_http_attempt_ms = now_ms;
        return;
    }

    g_last_http_attempt_ms = now_ms;

    WiFiClient client;
    client.setTimeout(HTTP_REQUEST_TIMEOUT_MS);
    HTTPClient http;
    http.setTimeout(HTTP_REQUEST_TIMEOUT_MS);
    http.setReuse(false);

    if (http.begin(client, url)) {
        http.addHeader("Content-Type", "application/json");
        const int http_code = http.POST(reinterpret_cast<uint8_t*>(g_http_body), body_len);
        http.end();

        if (http_code >= 200 && http_code < 300) {
            clear_http_queue();
            g_last_http_flush_ms = now_ms;
            g_http_backoff_ms = 0;
            return;
        }
    }

    g_http_backoff_ms = HTTP_RETRY_BACKOFF_MS;
}

void on_ws_event(WStype_t type, uint8_t* payload, size_t length) {
    switch (type) {
        case WStype_CONNECTED:
            g_ws_connected = true;
            clear_http_queue();
            g_http_backoff_ms = 0;
            send_status(Transport::Wifi);
            break;

        case WStype_DISCONNECTED:
            g_ws_connected = false;
            g_last_http_flush_ms = millis();
            break;

        case WStype_TEXT:
            if (payload != nullptr && length > 0) {
                handle_command_json(reinterpret_cast<const char*>(payload), length, Transport::Wifi);
            }
            break;

        default:
            break;
    }
}

void on_ws_server_event(uint8_t num, WStype_t type, uint8_t* payload, size_t length) {
    switch (type) {
        case WStype_CONNECTED:
            send_status(Transport::WifiAp, num);
            break;

        case WStype_TEXT:
            if (payload != nullptr && length > 0) {
                handle_command_json(reinterpret_cast<const char*>(payload),
                                    length,
                                    Transport::WifiAp,
                                    num);
            }
            break;

        default:
            break;
    }
}

void start_softap() {
    const bool use_wpa2 = thrust_core::softap_has_valid_wpa2_password(SOFTAP_PASSWORD);
    const bool ap_ok = use_wpa2
        ? WiFi.softAP(SOFTAP_SSID, SOFTAP_PASSWORD)
        : WiFi.softAP(SOFTAP_SSID);
    if (ap_ok) {
        g_ws_server.begin();
        g_ws_server.onEvent(on_ws_server_event);
        g_softap_active = true;
    } else {
        g_softap_active = false;
    }
}

void setup_wifi() {
    const char* sta_ssid = ENABLE_WIFI_STREAM ? kWifiSsid : "";
    const thrust_core::WifiModePolicy policy =
        thrust_core::SelectWifiModePolicy(ENABLE_SOFTAP, sta_ssid, SOFTAP_PASSWORD);

    WiFi.persistent(false);

    switch (policy) {
        case thrust_core::WifiModePolicy::Off:
            g_wifi_state = WifiState::Disabled;
            g_softap_active = false;
            WiFi.mode(WIFI_OFF);
            return;

        case thrust_core::WifiModePolicy::ApOnly:
            g_wifi_state = WifiState::Disabled;
            WiFi.mode(WIFI_AP);
            start_softap();
            return;

        case thrust_core::WifiModePolicy::StaOnly:
            g_softap_active = false;
            WiFi.mode(WIFI_STA);
            break;

        case thrust_core::WifiModePolicy::ApAndSta:
            WiFi.mode(WIFI_AP_STA);
            start_softap();
            break;
    }

    WiFi.setAutoReconnect(true);
    WiFi.hostname(kDeviceId);
    WiFi.begin(kWifiSsid, kWifiPassword);
    g_wifi_state = WifiState::Connecting;
    g_wifi_attempt_ms = millis();
}

void poll_wifi_and_ws(uint32_t now_ms) {
    if (g_wifi_state == WifiState::Disabled) {
        return;
    }

    const wl_status_t status = WiFi.status();
    if (status == WL_CONNECTED) {
        if (g_wifi_state != WifiState::Connected) {
            g_wifi_state = WifiState::Connected;
            g_last_http_flush_ms = now_ms;
            if (is_backend_configured() && !g_ws_initialized) {
                g_ws_client.begin(kBackendHost, BACKEND_PORT, kBackendWsPath);
                g_ws_client.onEvent(on_ws_event);
                g_ws_client.setReconnectInterval(WS_RECONNECT_INTERVAL_MS);
                g_ws_initialized = true;
            }
        }
        if (g_ws_initialized) {
            g_ws_client.loop();
        }
        return;
    }

    // Not connected to Wi-Fi.
    if (g_wifi_state == WifiState::Connected) {
        g_wifi_state = WifiState::Idle;
        g_ws_connected = false;
        g_wifi_attempt_ms = now_ms;
        return;
    }

    if (g_wifi_state == WifiState::Connecting) {
        if (static_cast<uint32_t>(now_ms - g_wifi_attempt_ms) >= WIFI_CONNECT_TIMEOUT_MS) {
            WiFi.disconnect();
            g_wifi_state = WifiState::Idle;
            g_wifi_attempt_ms = now_ms;
        }
        return;
    }

    // Idle: wait before retrying association.
    if (static_cast<uint32_t>(now_ms - g_wifi_attempt_ms) >= WIFI_RETRY_INTERVAL_MS) {
        WiFi.begin(kWifiSsid, kWifiPassword);
        g_wifi_state = WifiState::Connecting;
        g_wifi_attempt_ms = now_ms;
    }
}

void finalize_pending_op() {
    const PendingOp op = g_pending_op;
    g_pending_op = PendingOp{};

    if (op.collected == 0) {
        const char* cmd_name = (op.kind == PendingOpKind::Tare) ? "tare" : "calibrate";
        send_ack(op.source, cmd_name, false, "No HX711 samples collected", true, false, 0, op.client_num);
        return;
    }

    const int32_t mean_raw = static_cast<int32_t>(
        std::llround(static_cast<double>(op.sum_raw) / static_cast<double>(op.collected)));

    if (op.kind == PendingOpKind::Tare) {
        g_calibrator.tare(mean_raw);
        if (!save_calibration_to_eeprom()) {
            send_ack(op.source,
                     "tare",
                     false,
                     "Tare applied in RAM, but EEPROM commit failed",
                     true,
                     false,
                     0,
                     op.client_num);
            return;
        }
        send_ack(op.source, "tare", true, "Tare completed", true, false, 0, op.client_num);
        return;
    }

    if (op.kind == PendingOpKind::Calibrate) {
        if (!g_calibrator.calibrate_known_weight(mean_raw, op.known_weight_g)) {
            send_ack(op.source,
                     "calibrate",
                     false,
                     "Calibration failed: invalid weight or mean_raw equals offset",
                     true,
                     false,
                     0,
                     op.client_num);
            return;
        }
        if (!save_calibration_to_eeprom()) {
            send_ack(op.source,
                     "calibrate",
                     false,
                     "Calibration applied in RAM, but EEPROM commit failed",
                     true,
                     false,
                     0,
                     op.client_num);
            return;
        }
        send_ack(op.source, "calibrate", true, "Calibration completed", true, false, 0, op.client_num);
    }
}

void service_pending_op_timeout(uint32_t now_ms) {
    if (g_pending_op.kind == PendingOpKind::None) {
        return;
    }
    if (static_cast<uint32_t>(now_ms - g_pending_op.started_ms) >= g_pending_op.timeout_ms) {
        const PendingOp op = g_pending_op;
        g_pending_op = PendingOp{};
        const char* cmd_name = (op.kind == PendingOpKind::Tare) ? "tare" : "calibrate";
        send_ack(op.source, cmd_name, false, "HX711 timeout waiting for samples", true, false, 0, op.client_num);
    }
}

void poll_hx711(uint32_t now_ms) {
    if (!g_scale.is_ready()) {
        return;
    }

    const int32_t raw_reading = static_cast<int32_t>(g_scale.read());
    g_last_hx711_ready_ms = now_ms;
    g_hx711_seen_ready = true;

    // Accumulate raw samples directly for tare/calibrate so stale pre-weight
    // filter entries cannot bias immediate calibration commands.
    if (g_pending_op.kind != PendingOpKind::None) {
        g_pending_op.sum_raw += static_cast<int64_t>(raw_reading);
        ++g_pending_op.collected;
        if (g_pending_op.collected >= g_pending_op.target_samples) {
            finalize_pending_op();
        }
    }

    g_rate_estimator.record(now_ms);
    const int32_t filtered_raw = g_filter.update(raw_reading);
    const double thrust_g = g_calibrator.raw_to_grams(filtered_raw);
    const double thrust_n = thrust_core::ThrustCalibrator::grams_to_newtons(thrust_g);

    thrust_core::SampleMessage sample;
    sample.device_id = kDeviceId;
    sample.seq = ++g_seq;
    sample.device_ms = now_ms;
    sample.raw = filtered_raw;
    sample.thrust_g = thrust_g;
    sample.thrust_n = thrust_n;
    sample.rate_hz = g_rate_estimator.rate_hz();
    sample.tared = g_calibrator.tared();

    const size_t len = thrust_core::serialize_sample_json(sample, g_tx_buf, sizeof(g_tx_buf));
    if (len == 0) {
        return;
    }

    if (ENABLE_SERIAL_STREAM) {
        emit_json_line(g_tx_buf, len, Transport::SerialPort);
    }

    if (g_ws_connected) {
        emit_json_line(g_tx_buf, len, Transport::Wifi);
    } else if (ENABLE_HTTP_FALLBACK && is_backend_configured() && g_wifi_state == WifiState::Connected) {
        enqueue_http_sample(sample);
    }

    if (g_softap_active && g_ws_server.connectedClients() > 0) {
        g_ws_server.broadcastTXT(g_tx_buf, len);
    }
}

}  // namespace

void setup() {
    Serial.begin(SERIAL_BAUD);
    EEPROM.begin(EEPROM_SIZE);
    load_calibration_from_eeprom();

    g_scale.begin(HX711_DOUT_PIN, HX711_SCK_PIN, HX711_GAIN);

    setup_wifi();

    if (ENABLE_SERIAL_STREAM) {
        send_status(Transport::SerialPort);
    }
}

void loop() {
    const uint32_t now_ms = millis();

    poll_serial_commands();
    poll_wifi_and_ws(now_ms);
    if (g_softap_active) {
        g_ws_server.loop();
    }
    poll_hx711(now_ms);
    service_pending_op_timeout(now_ms);
    flush_http_queue(now_ms);

    yield();
}
