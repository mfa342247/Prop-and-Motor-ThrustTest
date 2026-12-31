#include "thrust_core.h"

#include <ArduinoJson.h>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace thrust_core {

namespace {

inline void write_le32(uint8_t* dst, uint32_t value) {
    dst[0] = static_cast<uint8_t>(value & 0xFFu);
    dst[1] = static_cast<uint8_t>((value >> 8) & 0xFFu);
    dst[2] = static_cast<uint8_t>((value >> 16) & 0xFFu);
    dst[3] = static_cast<uint8_t>((value >> 24) & 0xFFu);
}

inline uint32_t read_le32(const uint8_t* src) {
    return static_cast<uint32_t>(src[0]) |
           (static_cast<uint32_t>(src[1]) << 8) |
           (static_cast<uint32_t>(src[2]) << 16) |
           (static_cast<uint32_t>(src[3]) << 24);
}

inline void pack_calibration_payload(const CalibrationData& data, uint8_t payload[13]) {
    uint32_t offset_bits = 0;
    std::memcpy(&offset_bits, &data.offset, sizeof(offset_bits));
    uint32_t scale_bits = 0;
    std::memcpy(&scale_bits, &data.scale_factor, sizeof(scale_bits));

    write_le32(payload + 0, offset_bits);
    write_le32(payload + 4, scale_bits);
    payload[8] = data.tared ? 1u : 0u;
    write_le32(payload + 9, data.magic);
}

inline bool is_valid_scale(float scale_factor) {
    return std::isfinite(scale_factor) && scale_factor != 0.0f;
}

inline double sanitize_finite(double value) {
    return std::isfinite(value) ? value : 0.0;
}

inline bool parse_samples_field(JsonDocument& doc, uint16_t& out_samples, std::string& out_error) {
    if (doc["samples"].isNull()) {
        out_samples = kDefaultCommandSamples;
        return true;
    }
    if (!doc["samples"].is<int64_t>()) {
        out_error = "samples must be an integer";
        return false;
    }
    const int64_t val = doc["samples"].as<int64_t>();
    if (val < 1 || val > static_cast<int64_t>(kMaxCommandSamples)) {
        out_error = "samples must be between 1 and 200";
        return false;
    }
    out_samples = static_cast<uint16_t>(val);
    return true;
}

inline size_t serialize_doc_to_buffer(const JsonDocument& doc, char* out, size_t out_size) {
    if (out == nullptr || out_size == 0) {
        return 0;
    }
    const size_t needed = measureJson(doc);
    if (needed + 1 > out_size) {
        out[0] = '\0';
        return 0;
    }
    const size_t written = serializeJson(doc, out, out_size);
    if (written >= out_size) {
        out[0] = '\0';
        return 0;
    }
    out[written] = '\0';
    return written;
}

}  // namespace

// ---------------------------------------------------------------------------
// CRC32 & CalibrationData helpers
// ---------------------------------------------------------------------------
uint32_t crc32_ieee(const uint8_t* data, size_t len) {
    if (data == nullptr && len > 0) {
        return 0;
    }
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; ++i) {
        crc ^= static_cast<uint32_t>(data[i]);
        for (int bit = 0; bit < 8; ++bit) {
            const uint32_t mask = (crc & 1u) ? 0xEDB88320u : 0u;
            crc = (crc >> 1) ^ mask;
        }
    }
    return ~crc;
}

uint32_t compute_calibration_crc(const CalibrationData& data) {
    uint8_t payload[13]{};
    pack_calibration_payload(data, payload);
    return crc32_ieee(payload, sizeof(payload));
}

void finalize_calibration_crc(CalibrationData& data) {
    data.magic = kCalibrationMagic;
    data.crc32 = compute_calibration_crc(data);
}

bool is_calibration_valid(const CalibrationData& data) {
    if (data.magic != kCalibrationMagic) {
        return false;
    }
    if (!is_valid_scale(data.scale_factor)) {
        return false;
    }
    return data.crc32 == compute_calibration_crc(data);
}

void serialize_calibration(const CalibrationData& data, uint8_t out[kCalibrationSerializedSize]) {
    if (out == nullptr) {
        return;
    }
    CalibrationData copy = data;
    copy.crc32 = compute_calibration_crc(copy);
    pack_calibration_payload(copy, out);
    write_le32(out + 13, copy.crc32);
}

bool deserialize_calibration(const uint8_t in[kCalibrationSerializedSize], CalibrationData& out) {
    if (in == nullptr) {
        return false;
    }
    CalibrationData candidate{};
    const uint32_t offset_bits = read_le32(in + 0);
    std::memcpy(&candidate.offset, &offset_bits, sizeof(candidate.offset));
    const uint32_t scale_bits = read_le32(in + 4);
    std::memcpy(&candidate.scale_factor, &scale_bits, sizeof(candidate.scale_factor));
    if (in[8] > 1u) {
        return false;
    }
    candidate.tared = (in[8] != 0u);
    candidate.magic = read_le32(in + 9);
    candidate.crc32 = read_le32(in + 13);

    if (!is_calibration_valid(candidate)) {
        return false;
    }
    out = candidate;
    return true;
}

// ---------------------------------------------------------------------------
// Median3Filter
// ---------------------------------------------------------------------------
Median3Filter::Median3Filter(float ema_alpha) {
    set_ema_alpha(ema_alpha);
}

void Median3Filter::reset() {
    buffer_.fill(0);
    index_ = 0;
    count_ = 0;
    ema_initialized_ = false;
    ema_state_ = 0.0;
}

void Median3Filter::set_ema_alpha(float alpha) {
    if (std::isfinite(alpha) && alpha > 0.0f && alpha < 1.0f) {
        ema_alpha_ = alpha;
    } else {
        ema_alpha_ = 1.0f;
    }
    ema_initialized_ = false;
    ema_state_ = 0.0;
}

int32_t Median3Filter::median_of_buffer() const {
    if (count_ == 0) {
        return 0;
    }
    if (count_ == 1) {
        return buffer_[0];
    }
    if (count_ == 2) {
        const int64_t sum = static_cast<int64_t>(buffer_[0]) + static_cast<int64_t>(buffer_[1]);
        return static_cast<int32_t>(sum / 2);
    }

    int32_t a = buffer_[0];
    int32_t b = buffer_[1];
    int32_t c = buffer_[2];
    if (a > b) {
        std::swap(a, b);
    }
    if (b > c) {
        std::swap(b, c);
    }
    if (a > b) {
        std::swap(a, b);
    }
    return b;
}

int32_t Median3Filter::update(int32_t sample) {
    const double filtered = update_filtered(sample);
    return static_cast<int32_t>(std::llround(filtered));
}

double Median3Filter::update_filtered(int32_t sample) {
    buffer_[index_] = sample;
    index_ = (index_ + 1u) % 3u;
    if (count_ < 3u) {
        ++count_;
    }

    const double med = static_cast<double>(median_of_buffer());
    if (!ema_enabled()) {
        ema_initialized_ = true;
        ema_state_ = med;
        return med;
    }

    if (!ema_initialized_) {
        ema_initialized_ = true;
        ema_state_ = med;
    } else {
        const double a = static_cast<double>(ema_alpha_);
        ema_state_ = a * med + (1.0 - a) * ema_state_;
    }
    return ema_state_;
}

// ---------------------------------------------------------------------------
// ThrustCalibrator
// ---------------------------------------------------------------------------
ThrustCalibrator::ThrustCalibrator(const CalibrationData& data) {
    if (is_valid_scale(data.scale_factor)) {
        data_ = data;
        finalize_calibration_crc(data_);
    } else {
        data_ = CalibrationData{};
        finalize_calibration_crc(data_);
    }
}

void ThrustCalibrator::tare(int32_t mean_raw) {
    data_.offset = mean_raw;
    data_.tared = true;
    finalize_calibration_crc(data_);
}

bool ThrustCalibrator::calibrate_known_weight(int32_t mean_raw, double known_weight_g) {
    if (!std::isfinite(known_weight_g) || known_weight_g <= 0.0) {
        return false;
    }
    const double delta = static_cast<double>(mean_raw) - static_cast<double>(data_.offset);
    if (delta == 0.0) {
        return false;
    }
    const double computed = delta / known_weight_g;
    if (!std::isfinite(computed) || computed == 0.0) {
        return false;
    }
    const float sf = static_cast<float>(computed);
    if (!is_valid_scale(sf)) {
        return false;
    }
    data_.scale_factor = sf;
    finalize_calibration_crc(data_);
    return true;
}

bool ThrustCalibrator::set_calibration(int32_t offset, float scale_factor, bool tared) {
    if (!is_valid_scale(scale_factor)) {
        return false;
    }
    data_.offset = offset;
    data_.scale_factor = scale_factor;
    data_.tared = tared;
    finalize_calibration_crc(data_);
    return true;
}

bool ThrustCalibrator::load_data(const CalibrationData& data) {
    if (!is_calibration_valid(data)) {
        return false;
    }
    data_ = data;
    return true;
}

CalibrationData ThrustCalibrator::to_data() const {
    CalibrationData copy = data_;
    finalize_calibration_crc(copy);
    return copy;
}

bool ThrustCalibrator::is_scale_valid() const {
    return is_valid_scale(data_.scale_factor);
}

bool ThrustCalibrator::try_raw_to_grams(int32_t raw, double& out_g) const {
    if (!is_valid_scale(data_.scale_factor)) {
        out_g = 0.0;
        return false;
    }
    const double delta = static_cast<double>(raw) - static_cast<double>(data_.offset);
    const double grams = delta / static_cast<double>(data_.scale_factor);
    if (!std::isfinite(grams)) {
        out_g = 0.0;
        return false;
    }
    out_g = grams;
    return true;
}

double ThrustCalibrator::raw_to_grams(int32_t raw) const {
    double grams = 0.0;
    try_raw_to_grams(raw, grams);
    return grams;
}

double ThrustCalibrator::grams_to_newtons(double thrust_g) {
    return sanitize_finite(thrust_g * kGramsToNewtons);
}

double ThrustCalibrator::grams_to_kgf(double thrust_g) {
    return sanitize_finite(thrust_g * kGramsToKgf);
}

// ---------------------------------------------------------------------------
// RateEstimator
// ---------------------------------------------------------------------------
RateEstimator::RateEstimator(size_t window_size) {
    if (window_size < 2u) {
        window_size_ = 2u;
    } else if (window_size > kMaxWindowSize) {
        window_size_ = kMaxWindowSize;
    } else {
        window_size_ = window_size;
    }
}

void RateEstimator::reset() {
    timestamps_.fill(0);
    head_ = 0;
    count_ = 0;
}

void RateEstimator::record(uint32_t device_ms) {
    if (count_ > 0) {
        const size_t newest_idx = (head_ + window_size_ - 1u) % window_size_;
        const uint32_t newest_ms = timestamps_[newest_idx];
        // Handle backwards jump in timestamps (non-wraparound reset/test reuse).
        if (static_cast<int32_t>(device_ms - newest_ms) < 0) {
            reset();
        }
    }

    timestamps_[head_] = device_ms;
    head_ = (head_ + 1u) % window_size_;
    if (count_ < window_size_) {
        ++count_;
    }
}

double RateEstimator::rate_hz() const {
    if (count_ < 2u) {
        return 0.0;
    }
    const size_t oldest_idx = (count_ == window_size_) ? head_ : 0u;
    const size_t newest_idx = (head_ + window_size_ - 1u) % window_size_;
    const uint32_t elapsed_ms = static_cast<uint32_t>(timestamps_[newest_idx] - timestamps_[oldest_idx]);
    if (elapsed_ms == 0u) {
        return 0.0;
    }
    return (static_cast<double>(count_ - 1u) * 1000.0) / static_cast<double>(elapsed_ms);
}

// ---------------------------------------------------------------------------
// Protocol serializers
// ---------------------------------------------------------------------------
size_t serialize_sample_json(const SampleMessage& msg, char* out, size_t out_size) {
    JsonDocument doc;
    doc["type"] = "sample";
    doc["device_id"] = msg.device_id;
    doc["seq"] = msg.seq;
    doc["device_ms"] = msg.device_ms;
    doc["raw"] = msg.raw;
    doc["thrust_g"] = sanitize_finite(msg.thrust_g);
    doc["thrust_n"] = sanitize_finite(msg.thrust_n);
    doc["rate_hz"] = sanitize_finite(msg.rate_hz);
    doc["tared"] = msg.tared;
    return serialize_doc_to_buffer(doc, out, out_size);
}

size_t serialize_status_json(const StatusMessage& msg, char* out, size_t out_size) {
    JsonDocument doc;
    doc["type"] = "status";
    doc["device_id"] = msg.device_id;
    doc["fw_version"] = msg.fw_version;
    doc["offset"] = msg.offset;
    doc["scale_factor"] = sanitize_finite(static_cast<double>(msg.scale_factor));
    doc["tared"] = msg.tared;
    doc["hx711_ready"] = msg.hx711_ready;
    doc["transport"] = msg.transport;
    if (msg.has_rssi) {
        doc["rssi"] = msg.rssi;
    }
    return serialize_doc_to_buffer(doc, out, out_size);
}

size_t serialize_ack_json(const AckMessage& msg, char* out, size_t out_size) {
    JsonDocument doc;
    doc["type"] = "ack";
    doc["device_id"] = msg.device_id;
    doc["cmd"] = msg.cmd;
    doc["ok"] = msg.ok;
    if (msg.has_calibration) {
        doc["offset"] = msg.offset;
        doc["scale_factor"] = sanitize_finite(static_cast<double>(msg.scale_factor));
    }
    if (msg.has_device_ms) {
        doc["device_ms"] = msg.device_ms;
    }
    doc["message"] = msg.message;
    return serialize_doc_to_buffer(doc, out, out_size);
}

size_t serialize_http_ingest_json(const char* device_id,
                                  const SampleMessage* samples,
                                  size_t sample_count,
                                  char* out,
                                  size_t out_size) {
    JsonDocument doc;
    doc["device_id"] = (device_id != nullptr) ? device_id : "";
    JsonArray arr = doc["samples"].to<JsonArray>();
    if (samples != nullptr) {
        for (size_t i = 0; i < sample_count; ++i) {
            JsonObject obj = arr.add<JsonObject>();
            obj["seq"] = samples[i].seq;
            obj["device_ms"] = samples[i].device_ms;
            obj["raw"] = samples[i].raw;
            obj["thrust_g"] = sanitize_finite(samples[i].thrust_g);
            obj["thrust_n"] = sanitize_finite(samples[i].thrust_n);
            obj["rate_hz"] = sanitize_finite(samples[i].rate_hz);
            obj["tared"] = samples[i].tared;
        }
    }
    return serialize_doc_to_buffer(doc, out, out_size);
}

std::string serialize_sample_json(const SampleMessage& msg) {
    std::string out;
    JsonDocument doc;
    doc["type"] = "sample";
    doc["device_id"] = msg.device_id;
    doc["seq"] = msg.seq;
    doc["device_ms"] = msg.device_ms;
    doc["raw"] = msg.raw;
    doc["thrust_g"] = sanitize_finite(msg.thrust_g);
    doc["thrust_n"] = sanitize_finite(msg.thrust_n);
    doc["rate_hz"] = sanitize_finite(msg.rate_hz);
    doc["tared"] = msg.tared;
    serializeJson(doc, out);
    return out;
}

std::string serialize_status_json(const StatusMessage& msg) {
    std::string out;
    JsonDocument doc;
    doc["type"] = "status";
    doc["device_id"] = msg.device_id;
    doc["fw_version"] = msg.fw_version;
    doc["offset"] = msg.offset;
    doc["scale_factor"] = sanitize_finite(static_cast<double>(msg.scale_factor));
    doc["tared"] = msg.tared;
    doc["hx711_ready"] = msg.hx711_ready;
    doc["transport"] = msg.transport;
    if (msg.has_rssi) {
        doc["rssi"] = msg.rssi;
    }
    serializeJson(doc, out);
    return out;
}

std::string serialize_ack_json(const AckMessage& msg) {
    std::string out;
    JsonDocument doc;
    doc["type"] = "ack";
    doc["device_id"] = msg.device_id;
    doc["cmd"] = msg.cmd;
    doc["ok"] = msg.ok;
    if (msg.has_calibration) {
        doc["offset"] = msg.offset;
        doc["scale_factor"] = sanitize_finite(static_cast<double>(msg.scale_factor));
    }
    if (msg.has_device_ms) {
        doc["device_ms"] = msg.device_ms;
    }
    doc["message"] = msg.message;
    serializeJson(doc, out);
    return out;
}

std::string serialize_http_ingest_json(const char* device_id,
                                       const SampleMessage* samples,
                                       size_t sample_count) {
    std::string out;
    JsonDocument doc;
    doc["device_id"] = (device_id != nullptr) ? device_id : "";
    JsonArray arr = doc["samples"].to<JsonArray>();
    if (samples != nullptr) {
        for (size_t i = 0; i < sample_count; ++i) {
            JsonObject obj = arr.add<JsonObject>();
            obj["seq"] = samples[i].seq;
            obj["device_ms"] = samples[i].device_ms;
            obj["raw"] = samples[i].raw;
            obj["thrust_g"] = sanitize_finite(samples[i].thrust_g);
            obj["thrust_n"] = sanitize_finite(samples[i].thrust_n);
            obj["rate_hz"] = sanitize_finite(samples[i].rate_hz);
            obj["tared"] = samples[i].tared;
        }
    }
    serializeJson(doc, out);
    return out;
}

// ---------------------------------------------------------------------------
// Command parser
// ---------------------------------------------------------------------------
ParsedCommand parse_command_json(const char* json) {
    if (json == nullptr) {
        ParsedCommand parsed;
        parsed.error = "Empty command payload";
        return parsed;
    }
    return parse_command_json(json, std::strlen(json));
}

ParsedCommand parse_command_json(const char* json, size_t len) {
    ParsedCommand parsed;
    if (json == nullptr || len == 0) {
        parsed.error = "Empty command payload";
        return parsed;
    }

    JsonDocument doc;
    const DeserializationError err = deserializeJson(doc, json, len);
    if (err) {
        parsed.error = std::string("Invalid JSON: ") + err.c_str();
        return parsed;
    }
    if (!doc.is<JsonObject>()) {
        parsed.error = "Command payload must be a JSON object";
        return parsed;
    }
    if (!doc["cmd"].is<const char*>()) {
        parsed.error = "Missing or non-string cmd field";
        return parsed;
    }

    const char* cmd_str = doc["cmd"].as<const char*>();
    parsed.raw_cmd = cmd_str;

    if (std::strcmp(cmd_str, "tare") == 0) {
        if (!parse_samples_field(doc, parsed.samples, parsed.error)) {
            return parsed;
        }
        parsed.type = CommandType::Tare;
        return parsed;
    }

    if (std::strcmp(cmd_str, "calibrate") == 0) {
        if (!doc["known_weight_g"].is<double>()) {
            parsed.error = "Missing or invalid known_weight_g";
            return parsed;
        }
        const double weight = doc["known_weight_g"].as<double>();
        if (!std::isfinite(weight) || weight <= 0.0) {
            parsed.error = "known_weight_g must be > 0";
            return parsed;
        }
        if (!parse_samples_field(doc, parsed.samples, parsed.error)) {
            return parsed;
        }
        parsed.known_weight_g = weight;
        parsed.type = CommandType::Calibrate;
        return parsed;
    }

    if (std::strcmp(cmd_str, "set_calibration") == 0) {
        if (!doc["offset"].is<int64_t>()) {
            parsed.error = "Missing or invalid offset";
            return parsed;
        }
        const int64_t raw_offset = doc["offset"].as<int64_t>();
        if (raw_offset < INT32_MIN || raw_offset > INT32_MAX) {
            parsed.error = "offset out of int32 range";
            return parsed;
        }
        if (!doc["scale_factor"].is<double>()) {
            parsed.error = "Missing or invalid scale_factor";
            return parsed;
        }
        const double raw_scale = doc["scale_factor"].as<double>();
        if (!std::isfinite(raw_scale) || raw_scale == 0.0) {
            parsed.error = "scale_factor must be finite and non-zero";
            return parsed;
        }
        const float scale_f = static_cast<float>(raw_scale);
        if (!is_valid_scale(scale_f)) {
            parsed.error = "scale_factor underflows float or is invalid";
            return parsed;
        }
        bool save = true;
        if (!doc["save"].isNull()) {
            if (!doc["save"].is<bool>()) {
                parsed.error = "save must be a boolean";
                return parsed;
            }
            save = doc["save"].as<bool>();
        }
        parsed.offset = static_cast<int32_t>(raw_offset);
        parsed.scale_factor = scale_f;
        parsed.save = save;
        parsed.type = CommandType::SetCalibration;
        return parsed;
    }

    if (std::strcmp(cmd_str, "get_status") == 0) {
        parsed.type = CommandType::GetStatus;
        return parsed;
    }

    if (std::strcmp(cmd_str, "ping") == 0) {
        parsed.type = CommandType::Ping;
        return parsed;
    }

    parsed.error = std::string("Unknown command: ") + cmd_str;
    return parsed;
}

// ---------------------------------------------------------------------------
// Wi-Fi SoftAP / STA mode selection & WPA2 password validation
// ---------------------------------------------------------------------------
WifiModePolicy SelectWifiModePolicy(bool enable_softap,
                                    const char* sta_ssid,
                                    const char* softap_password) {
    (void)softap_password;
    const bool has_sta = (sta_ssid != nullptr && sta_ssid[0] != '\0');
    if (enable_softap && has_sta) {
        return WifiModePolicy::ApAndSta;
    }
    if (enable_softap) {
        return WifiModePolicy::ApOnly;
    }
    if (has_sta) {
        return WifiModePolicy::StaOnly;
    }
    return WifiModePolicy::Off;
}

bool softap_has_valid_wpa2_password(const char* pw) {
    if (pw == nullptr) {
        return false;
    }
    return std::strlen(pw) >= 8u;
}

}  // namespace thrust_core
