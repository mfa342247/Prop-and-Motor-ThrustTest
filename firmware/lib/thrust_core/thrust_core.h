#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <string>

namespace thrust_core {

// ---------------------------------------------------------------------------
// Physics & protocol constants
// ---------------------------------------------------------------------------
constexpr double kStandardGravity = 9.80665;
constexpr double kGramsToNewtons = 0.00980665;  // G0 / 1000.0
constexpr double kGramsToKgf = 0.001;
constexpr uint32_t kCalibrationMagic = 0x54485253u;  // "THRS"
constexpr size_t kCalibrationSerializedSize = 17u;   // offset(4)+scale(4)+tared(1)+magic(4)+crc32(4)
constexpr uint16_t kDefaultCommandSamples = 20u;
constexpr uint16_t kMaxCommandSamples = 200u;

// ---------------------------------------------------------------------------
// CRC32 (IEEE 802.3 polynomial 0xEDB88320) & EEPROM calibration record
// ---------------------------------------------------------------------------
uint32_t crc32_ieee(const uint8_t* data, size_t len);

struct CalibrationData {
    int32_t offset = 0;
    float scale_factor = 1.0f;
    bool tared = false;
    uint32_t magic = kCalibrationMagic;
    uint32_t crc32 = 0;
};

uint32_t compute_calibration_crc(const CalibrationData& data);
void finalize_calibration_crc(CalibrationData& data);
bool is_calibration_valid(const CalibrationData& data);

// Deterministic little-endian serialization (no struct padding ambiguity).
void serialize_calibration(const CalibrationData& data, uint8_t out[kCalibrationSerializedSize]);
bool deserialize_calibration(const uint8_t in[kCalibrationSerializedSize], CalibrationData& out);

// ---------------------------------------------------------------------------
// Filtering: 3-sample median spike rejection + optional EMA smoothing
// ---------------------------------------------------------------------------
class Median3Filter {
public:
    Median3Filter() = default;
    explicit Median3Filter(float ema_alpha);

    void reset();
    void set_ema_alpha(float alpha);
    float ema_alpha() const { return ema_alpha_; }
    bool ema_enabled() const { return ema_alpha_ > 0.0f && ema_alpha_ < 1.0f; }

    // Applies 3-sample median spike rejection, followed by optional EMA
    // smoothing when 0.0f < ema_alpha < 1.0f (default 1.0f bypasses EMA).
    int32_t update(int32_t sample);
    double update_filtered(int32_t sample);

    size_t count() const { return count_; }

private:
    int32_t median_of_buffer() const;

    std::array<int32_t, 3> buffer_{};
    size_t index_ = 0;
    size_t count_ = 0;
    float ema_alpha_ = 1.0f;
    bool ema_initialized_ = false;
    double ema_state_ = 0.0;
};

// ---------------------------------------------------------------------------
// Calibration & unit conversion
// ---------------------------------------------------------------------------
class ThrustCalibrator {
public:
    ThrustCalibrator() = default;
    explicit ThrustCalibrator(const CalibrationData& data);

    void tare(int32_t mean_raw);
    bool calibrate_known_weight(int32_t mean_raw, double known_weight_g);
    bool set_calibration(int32_t offset, float scale_factor, bool tared = true);

    bool load_data(const CalibrationData& data);
    CalibrationData to_data() const;

    int32_t offset() const { return data_.offset; }
    float scale_factor() const { return data_.scale_factor; }
    bool tared() const { return data_.tared; }
    bool is_scale_valid() const;

    double raw_to_grams(int32_t raw) const;
    bool try_raw_to_grams(int32_t raw, double& out_g) const;

    static double grams_to_newtons(double thrust_g);
    static double grams_to_kgf(double thrust_g);

private:
    CalibrationData data_{};
};

// ---------------------------------------------------------------------------
// Sliding-window sample rate estimator (wrap-safe uint32_t millis)
// ---------------------------------------------------------------------------
class RateEstimator {
public:
    static constexpr size_t kMaxWindowSize = 64u;
    static constexpr size_t kDefaultWindowSize = 16u;

    explicit RateEstimator(size_t window_size = kDefaultWindowSize);

    void reset();
    void record(uint32_t device_ms);
    double rate_hz() const;
    size_t sample_count() const { return count_; }
    size_t window_size() const { return window_size_; }

private:
    std::array<uint32_t, kMaxWindowSize> timestamps_{};
    size_t window_size_ = kDefaultWindowSize;
    size_t head_ = 0;   // next write index
    size_t count_ = 0;
};

// ---------------------------------------------------------------------------
// Unified wire protocol structs, serializers & command parser (ArduinoJson v7)
// ---------------------------------------------------------------------------
struct SampleMessage {
    std::string device_id;
    uint32_t seq = 0;
    uint32_t device_ms = 0;
    int32_t raw = 0;
    double thrust_g = 0.0;
    double thrust_n = 0.0;
    double rate_hz = 0.0;
    bool tared = false;
};

struct StatusMessage {
    std::string device_id;
    std::string fw_version;
    int32_t offset = 0;
    float scale_factor = 1.0f;
    bool tared = false;
    bool hx711_ready = false;
    std::string transport;  // "serial", "wifi", or "wifi_ap"
    bool has_rssi = false;
    int32_t rssi = 0;
};

struct AckMessage {
    std::string device_id;
    std::string cmd;
    bool ok = false;
    bool has_calibration = false;
    int32_t offset = 0;
    float scale_factor = 1.0f;
    bool has_device_ms = false;
    uint32_t device_ms = 0;
    std::string message;
};

enum class CommandType {
    Invalid,
    Tare,
    Calibrate,
    SetCalibration,
    GetStatus,
    Ping,
};

struct ParsedCommand {
    CommandType type = CommandType::Invalid;
    std::string raw_cmd;
    uint16_t samples = kDefaultCommandSamples;
    double known_weight_g = 0.0;
    int32_t offset = 0;
    float scale_factor = 1.0f;
    bool save = true;
    std::string error;
};

// Serialize into caller buffer (null-terminated). Returns bytes written (excluding '\0'),
// or 0 if output did not fit.
size_t serialize_sample_json(const SampleMessage& msg, char* out, size_t out_size);
size_t serialize_status_json(const StatusMessage& msg, char* out, size_t out_size);
size_t serialize_ack_json(const AckMessage& msg, char* out, size_t out_size);
size_t serialize_http_ingest_json(const char* device_id,
                                  const SampleMessage* samples,
                                  size_t sample_count,
                                  char* out,
                                  size_t out_size);

// Convenience std::string overloads (handy for tests / dynamic payloads)
std::string serialize_sample_json(const SampleMessage& msg);
std::string serialize_status_json(const StatusMessage& msg);
std::string serialize_ack_json(const AckMessage& msg);
std::string serialize_http_ingest_json(const char* device_id,
                                       const SampleMessage* samples,
                                       size_t sample_count);

ParsedCommand parse_command_json(const char* json, size_t len);
ParsedCommand parse_command_json(const char* json);

// ---------------------------------------------------------------------------
// Wi-Fi SoftAP / STA mode selection & WPA2 password validation
// ---------------------------------------------------------------------------
enum class WifiModePolicy {
    Off,
    ApOnly,
    StaOnly,
    ApAndSta,
};

WifiModePolicy SelectWifiModePolicy(bool enable_softap,
                                    const char* sta_ssid,
                                    const char* softap_password);

bool softap_has_valid_wpa2_password(const char* pw);

}  // namespace thrust_core
