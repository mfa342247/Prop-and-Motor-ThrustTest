#include <ArduinoJson.h>
#include <unity.h>

#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include <string>

#include "thrust_core.h"

using namespace thrust_core;

void setUp() {}
void tearDown() {}

// ---------------------------------------------------------------------------
// Median3Filter (+ optional EMA)
// ---------------------------------------------------------------------------
void test_median3_rejects_single_bit_spike() {
    Median3Filter filter;
    TEST_ASSERT_EQUAL_INT32(1000, filter.update(1000));
    TEST_ASSERT_EQUAL_INT32(1000, filter.update(1000));
    TEST_ASSERT_EQUAL_INT32(1000, filter.update(999999));  // huge positive glitch
    TEST_ASSERT_EQUAL_INT32(1000, filter.update(1000));
    TEST_ASSERT_EQUAL_INT32(1000, filter.update(-999999)); // huge negative glitch
    TEST_ASSERT_EQUAL_INT32(1000, filter.update(1002));  // window: [1002, -999999, 1000]
    TEST_ASSERT_EQUAL_INT32(1002, filter.update(1004));  // window: [1002, 1004, 1000]
}

void test_median3_reset_and_warmup() {
    Median3Filter filter;
    filter.update(500);
    filter.update(700);
    TEST_ASSERT_EQUAL_INT32(600, filter.update(600));
    filter.reset();
    TEST_ASSERT_EQUAL_UINT32(0u, static_cast<uint32_t>(filter.count()));
    TEST_ASSERT_EQUAL_INT32(100, filter.update(100));
    TEST_ASSERT_EQUAL_INT32(150, filter.update(200));
}

void test_median3_optional_ema_smoothing() {
    Median3Filter filter(0.5f);
    TEST_ASSERT_TRUE(filter.ema_enabled());
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 100.0, filter.update_filtered(100));
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 100.0, filter.update_filtered(100));
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 100.0, filter.update_filtered(100));
    // Step to 200: median stays 100 until 2 samples are 200.
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 100.0, filter.update_filtered(200));
    // Now buffer is [100, 200, 200] -> median 200, EMA = 0.5*200 + 0.5*100 = 150.
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 150.0, filter.update_filtered(200));
    // Next: median 200, EMA = 0.5*200 + 0.5*150 = 175.
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 175.0, filter.update_filtered(200));

    // Alpha >= 1 or <= 0 disables EMA.
    filter.set_ema_alpha(1.0f);
    TEST_ASSERT_FALSE(filter.ema_enabled());
    filter.set_ema_alpha(0.0f);
    TEST_ASSERT_FALSE(filter.ema_enabled());
}

// ---------------------------------------------------------------------------
// ThrustCalibrator & Physics formulas
// ---------------------------------------------------------------------------
void test_calibrator_tare_and_known_weight() {
    ThrustCalibrator cal;
    TEST_ASSERT_FALSE(cal.tared());

    cal.tare(838860);
    TEST_ASSERT_TRUE(cal.tared());
    TEST_ASSERT_EQUAL_INT32(838860, cal.offset());

    // Put 500.0 g known weight -> raw increases by 500 * 420.5 = 210250
    TEST_ASSERT_TRUE(cal.calibrate_known_weight(838860 + 210250, 500.0));
    TEST_ASSERT_FLOAT_WITHIN(1e-3f, 420.5f, cal.scale_factor());

    const double g = cal.raw_to_grams(842150);
    const double expected_g = (842150.0 - 838860.0) / 420.5;
    TEST_ASSERT_DOUBLE_WITHIN(1e-4, expected_g, g);

    const double n = ThrustCalibrator::grams_to_newtons(1000.0);
    TEST_ASSERT_DOUBLE_WITHIN(1e-7, 9.80665, n);
    TEST_ASSERT_DOUBLE_WITHIN(1e-7, 1.0, ThrustCalibrator::grams_to_kgf(1000.0));
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 412.35 * 0.00980665, ThrustCalibrator::grams_to_newtons(412.35));
}

void test_calibrator_rejects_invalid_inputs() {
    ThrustCalibrator cal;
    TEST_ASSERT_TRUE(cal.set_calibration(800000, 400.0f, true));

    // Reject zero and negative known weights.
    TEST_ASSERT_FALSE(cal.calibrate_known_weight(900000, 0.0));
    TEST_ASSERT_FALSE(cal.calibrate_known_weight(900000, -100.0));
    TEST_ASSERT_FALSE(cal.calibrate_known_weight(900000, std::numeric_limits<double>::quiet_NaN()));
    TEST_ASSERT_FALSE(cal.calibrate_known_weight(900000, std::numeric_limits<double>::infinity()));

    // Reject mean_raw == offset.
    TEST_ASSERT_FALSE(cal.calibrate_known_weight(800000, 500.0));
    TEST_ASSERT_FLOAT_WITHIN(1e-4f, 400.0f, cal.scale_factor());

    // Reject zero and non-finite scale_factor without clobbering existing values.
    TEST_ASSERT_FALSE(cal.set_calibration(123, 0.0f, true));
    TEST_ASSERT_FALSE(cal.set_calibration(123, std::numeric_limits<float>::quiet_NaN(), true));
    TEST_ASSERT_FALSE(cal.set_calibration(123, std::numeric_limits<float>::infinity(), true));
    TEST_ASSERT_EQUAL_INT32(800000, cal.offset());
    TEST_ASSERT_FLOAT_WITHIN(1e-4f, 400.0f, cal.scale_factor());

    // Negative scale factor is valid (inverted load cell orientation).
    TEST_ASSERT_TRUE(cal.set_calibration(800000, -400.0f, true));
    TEST_ASSERT_DOUBLE_WITHIN(1e-4, 250.0, cal.raw_to_grams(700000));
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 250.0 * 0.00980665, ThrustCalibrator::grams_to_newtons(250.0));
}

void test_calibrator_zero_scale_guard_in_conversion() {
    CalibrationData bad{};
    bad.offset = 500;
    bad.scale_factor = 0.0f;
    finalize_calibration_crc(bad);

    ThrustCalibrator cal(bad);
    TEST_ASSERT_TRUE(cal.is_scale_valid());
    TEST_ASSERT_EQUAL_INT32(0, cal.offset());
    TEST_ASSERT_FLOAT_WITHIN(1e-6f, 1.0f, cal.scale_factor());
    double g = -1.0;
    TEST_ASSERT_TRUE(cal.try_raw_to_grams(500, g));
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 500.0, g);

    TEST_ASSERT_TRUE(cal.set_calibration(500, 10.0f, true));
    TEST_ASSERT_FALSE(cal.load_data(bad));
    TEST_ASSERT_FALSE(cal.set_calibration(123, -0.0f, true));
    TEST_ASSERT_EQUAL_INT32(500, cal.offset());
    TEST_ASSERT_FLOAT_WITHIN(1e-6f, 10.0f, cal.scale_factor());
}

// ---------------------------------------------------------------------------
// CalibrationData CRC32 & serialization round-trip
// ---------------------------------------------------------------------------
void test_calibration_crc32_roundtrip_and_corruption() {
    // Standard IEEE CRC32 check vector: "123456789" -> 0xCBF43926
    const char* vec = "123456789";
    TEST_ASSERT_EQUAL_HEX32(0xCBF43926u, crc32_ieee(reinterpret_cast<const uint8_t*>(vec), 9));

    CalibrationData original{};
    original.offset = 838860;
    original.scale_factor = 420.5f;
    original.tared = true;
    finalize_calibration_crc(original);
    TEST_ASSERT_EQUAL_HEX32(kCalibrationMagic, original.magic);
    TEST_ASSERT_TRUE(is_calibration_valid(original));

    uint8_t bytes[kCalibrationSerializedSize]{};
    serialize_calibration(original, bytes);

    CalibrationData decoded{};
    TEST_ASSERT_TRUE(deserialize_calibration(bytes, decoded));
    TEST_ASSERT_EQUAL_INT32(838860, decoded.offset);
    TEST_ASSERT_FLOAT_WITHIN(1e-6f, 420.5f, decoded.scale_factor);
    TEST_ASSERT_TRUE(decoded.tared);
    TEST_ASSERT_EQUAL_HEX32(kCalibrationMagic, decoded.magic);
    TEST_ASSERT_EQUAL_HEX32(original.crc32, decoded.crc32);

    // Flip one payload byte -> rejected.
    uint8_t corrupt_payload[kCalibrationSerializedSize]{};
    std::memcpy(corrupt_payload, bytes, sizeof(bytes));
    corrupt_payload[1] ^= 0x01u;
    TEST_ASSERT_FALSE(deserialize_calibration(corrupt_payload, decoded));

    // Flip magic byte -> rejected.
    uint8_t corrupt_magic[kCalibrationSerializedSize]{};
    std::memcpy(corrupt_magic, bytes, sizeof(bytes));
    corrupt_magic[10] ^= 0xFFu;
    TEST_ASSERT_FALSE(deserialize_calibration(corrupt_magic, decoded));

    // Invalid boolean byte -> rejected.
    uint8_t corrupt_bool[kCalibrationSerializedSize]{};
    std::memcpy(corrupt_bool, bytes, sizeof(bytes));
    corrupt_bool[8] = 2u;
    TEST_ASSERT_FALSE(deserialize_calibration(corrupt_bool, decoded));

    // Zero scale factor even with valid CRC -> rejected.
    CalibrationData zero_scale{};
    zero_scale.offset = 100;
    zero_scale.scale_factor = 0.0f;
    zero_scale.tared = true;
    finalize_calibration_crc(zero_scale);
    TEST_ASSERT_FALSE(is_calibration_valid(zero_scale));
}

// ---------------------------------------------------------------------------
// RateEstimator
// ---------------------------------------------------------------------------
void test_rate_estimator_10hz_80hz_and_wraparound() {
    RateEstimator est10(11);
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 0.0, est10.rate_hz());
    est10.record(0);
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 0.0, est10.rate_hz());
    for (uint32_t i = 1; i <= 15; ++i) {
        est10.record(i * 100u);
    }
    TEST_ASSERT_DOUBLE_WITHIN(0.05, 10.0, est10.rate_hz());

    // 80 Hz (12.5 ms alternating 12 / 13 ms)
    RateEstimator est80(17);
    uint32_t t = 1000u;
    for (int i = 0; i < 32; ++i) {
        est80.record(t);
        t += (i % 2 == 0) ? 12u : 13u;
    }
    TEST_ASSERT_DOUBLE_WITHIN(0.1, 80.0, est80.rate_hz());

    // uint32_t millis() wraparound across 0xFFFFFFFF -> 0
    RateEstimator est_wrap(5);
    const uint32_t start = 0xFFFFFF00u;
    for (uint32_t i = 0; i < 6; ++i) {
        est_wrap.record(start + i * 100u);
    }
    TEST_ASSERT_DOUBLE_WITHIN(0.05, 10.0, est_wrap.rate_hz());

    // Zero elapsed time does not divide by zero.
    RateEstimator est_zero(4);
    est_zero.record(500u);
    est_zero.record(500u);
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 0.0, est_zero.rate_hz());
}

// ---------------------------------------------------------------------------
// Wire protocol JSON serializers
// ---------------------------------------------------------------------------
void test_serialize_sample_json() {
    SampleMessage msg;
    msg.device_id = "esp8266-thrust-01";
    msg.seq = 1042u;
    msg.device_ms = 48250u;
    msg.raw = 842150;
    msg.thrust_g = 412.35;
    msg.thrust_n = 4.0438;
    msg.rate_hz = 80.0;
    msg.tared = true;

    const std::string json = serialize_sample_json(msg);
    JsonDocument doc;
    TEST_ASSERT_FALSE(deserializeJson(doc, json));
    TEST_ASSERT_EQUAL_STRING("sample", doc["type"].as<const char*>());
    TEST_ASSERT_EQUAL_STRING("esp8266-thrust-01", doc["device_id"].as<const char*>());
    TEST_ASSERT_EQUAL_UINT32(1042u, doc["seq"].as<uint32_t>());
    TEST_ASSERT_EQUAL_UINT32(48250u, doc["device_ms"].as<uint32_t>());
    TEST_ASSERT_EQUAL_INT32(842150, doc["raw"].as<int32_t>());
    TEST_ASSERT_DOUBLE_WITHIN(1e-4, 412.35, doc["thrust_g"].as<double>());
    TEST_ASSERT_DOUBLE_WITHIN(1e-4, 4.0438, doc["thrust_n"].as<double>());
    TEST_ASSERT_DOUBLE_WITHIN(1e-4, 80.0, doc["rate_hz"].as<double>());
    TEST_ASSERT_TRUE(doc["tared"].as<bool>());

    char buf[256]{};
    const size_t n = serialize_sample_json(msg, buf, sizeof(buf));
    TEST_ASSERT_GREATER_THAN_UINT32(0u, static_cast<uint32_t>(n));
    TEST_ASSERT_EQUAL_STRING(json.c_str(), buf);
}

void test_serialize_status_json_wifi_and_serial() {
    StatusMessage wifi_status;
    wifi_status.device_id = "esp8266-thrust-01";
    wifi_status.fw_version = "1.0.0";
    wifi_status.offset = 838860;
    wifi_status.scale_factor = 420.5f;
    wifi_status.tared = true;
    wifi_status.hx711_ready = true;
    wifi_status.transport = "wifi";
    wifi_status.has_rssi = true;
    wifi_status.rssi = -58;

    JsonDocument doc_wifi;
    TEST_ASSERT_FALSE(deserializeJson(doc_wifi, serialize_status_json(wifi_status)));
    TEST_ASSERT_EQUAL_STRING("status", doc_wifi["type"].as<const char*>());
    TEST_ASSERT_EQUAL_STRING("1.0.0", doc_wifi["fw_version"].as<const char*>());
    TEST_ASSERT_EQUAL_INT32(838860, doc_wifi["offset"].as<int32_t>());
    TEST_ASSERT_FLOAT_WITHIN(1e-3f, 420.5f, doc_wifi["scale_factor"].as<float>());
    TEST_ASSERT_TRUE(doc_wifi["tared"].as<bool>());
    TEST_ASSERT_TRUE(doc_wifi["hx711_ready"].as<bool>());
    TEST_ASSERT_EQUAL_STRING("wifi", doc_wifi["transport"].as<const char*>());
    TEST_ASSERT_EQUAL_INT32(-58, doc_wifi["rssi"].as<int32_t>());

    StatusMessage serial_status = wifi_status;
    serial_status.transport = "serial";
    serial_status.has_rssi = false;
    JsonDocument doc_serial;
    TEST_ASSERT_FALSE(deserializeJson(doc_serial, serialize_status_json(serial_status)));
    TEST_ASSERT_EQUAL_STRING("serial", doc_serial["transport"].as<const char*>());
    TEST_ASSERT_TRUE(doc_serial["rssi"].isNull());
}

void test_serialize_status_json_wifi_ap() {
    StatusMessage ap_status;
    ap_status.device_id = "esp8266-thrust-01";
    ap_status.fw_version = "1.0.0";
    ap_status.offset = 838860;
    ap_status.scale_factor = 420.5f;
    ap_status.tared = true;
    ap_status.hx711_ready = true;
    ap_status.transport = "wifi_ap";
    ap_status.has_rssi = false;

    JsonDocument doc_ap;
    TEST_ASSERT_FALSE(deserializeJson(doc_ap, serialize_status_json(ap_status)));
    TEST_ASSERT_EQUAL_STRING("status", doc_ap["type"].as<const char*>());
    TEST_ASSERT_EQUAL_STRING("wifi_ap", doc_ap["transport"].as<const char*>());
    TEST_ASSERT_TRUE(doc_ap["rssi"].isNull());
}

// ---------------------------------------------------------------------------
// Wi-Fi mode policy & SoftAP WPA2 password validation
// ---------------------------------------------------------------------------
void test_select_wifi_mode_policy() {
    // Both disabled -> Off
    TEST_ASSERT_EQUAL(WifiModePolicy::Off, SelectWifiModePolicy(false, "", ""));
    TEST_ASSERT_EQUAL(WifiModePolicy::Off, SelectWifiModePolicy(false, nullptr, nullptr));

    // SoftAP enabled, STA empty -> ApOnly
    TEST_ASSERT_EQUAL(WifiModePolicy::ApOnly, SelectWifiModePolicy(true, "", ""));
    TEST_ASSERT_EQUAL(WifiModePolicy::ApOnly, SelectWifiModePolicy(true, nullptr, "secret123"));
    TEST_ASSERT_EQUAL(WifiModePolicy::ApOnly, SelectWifiModePolicy(true, "", "short"));

    // SoftAP disabled, STA configured -> StaOnly
    TEST_ASSERT_EQUAL(WifiModePolicy::StaOnly, SelectWifiModePolicy(false, "BenchWiFi", ""));

    // Both enabled -> ApAndSta
    TEST_ASSERT_EQUAL(WifiModePolicy::ApAndSta, SelectWifiModePolicy(true, "BenchWiFi", ""));
    TEST_ASSERT_EQUAL(WifiModePolicy::ApAndSta, SelectWifiModePolicy(true, "BenchWiFi", "secret123"));
}

void test_softap_has_valid_wpa2_password() {
    // Empty or null -> open AP (false)
    TEST_ASSERT_FALSE(softap_has_valid_wpa2_password(nullptr));
    TEST_ASSERT_FALSE(softap_has_valid_wpa2_password(""));

    // 1..7 chars -> invalid WPA2 password, fallback to open AP (false)
    TEST_ASSERT_FALSE(softap_has_valid_wpa2_password("a"));
    TEST_ASSERT_FALSE(softap_has_valid_wpa2_password("1234567"));

    // >= 8 chars -> valid WPA2 password (true)
    TEST_ASSERT_TRUE(softap_has_valid_wpa2_password("12345678"));
    TEST_ASSERT_TRUE(softap_has_valid_wpa2_password("thrustbench-pass"));
}

void test_serialize_ack_and_http_ingest_json() {
    AckMessage tare_ack;
    tare_ack.device_id = "esp8266-thrust-01";
    tare_ack.cmd = "tare";
    tare_ack.ok = true;
    tare_ack.has_calibration = true;
    tare_ack.offset = 838860;
    tare_ack.scale_factor = 420.5f;
    tare_ack.message = "Tare completed";

    JsonDocument doc_tare;
    TEST_ASSERT_FALSE(deserializeJson(doc_tare, serialize_ack_json(tare_ack)));
    TEST_ASSERT_EQUAL_STRING("ack", doc_tare["type"].as<const char*>());
    TEST_ASSERT_EQUAL_STRING("tare", doc_tare["cmd"].as<const char*>());
    TEST_ASSERT_TRUE(doc_tare["ok"].as<bool>());
    TEST_ASSERT_EQUAL_INT32(838860, doc_tare["offset"].as<int32_t>());
    TEST_ASSERT_FLOAT_WITHIN(1e-3f, 420.5f, doc_tare["scale_factor"].as<float>());
    TEST_ASSERT_EQUAL_STRING("Tare completed", doc_tare["message"].as<const char*>());

    AckMessage ping_ack;
    ping_ack.device_id = "esp8266-thrust-01";
    ping_ack.cmd = "ping";
    ping_ack.ok = true;
    ping_ack.has_device_ms = true;
    ping_ack.device_ms = 48300u;
    ping_ack.message = "pong";

    JsonDocument doc_ping;
    TEST_ASSERT_FALSE(deserializeJson(doc_ping, serialize_ack_json(ping_ack)));
    TEST_ASSERT_EQUAL_STRING("ping", doc_ping["cmd"].as<const char*>());
    TEST_ASSERT_EQUAL_UINT32(48300u, doc_ping["device_ms"].as<uint32_t>());
    TEST_ASSERT_EQUAL_STRING("pong", doc_ping["message"].as<const char*>());
    TEST_ASSERT_TRUE(doc_ping["offset"].isNull());

    SampleMessage samples[2]{};
    samples[0].seq = 1042u;
    samples[0].device_ms = 48250u;
    samples[0].raw = 842150;
    samples[0].thrust_g = 412.35;
    samples[0].thrust_n = 4.0438;
    samples[0].rate_hz = 80.0;
    samples[0].tared = true;
    samples[1] = samples[0];
    samples[1].seq = 1043u;

    JsonDocument doc_batch;
    TEST_ASSERT_FALSE(deserializeJson(
        doc_batch, serialize_http_ingest_json("esp8266-thrust-01", samples, 2)));
    TEST_ASSERT_EQUAL_STRING("esp8266-thrust-01", doc_batch["device_id"].as<const char*>());
    TEST_ASSERT_EQUAL_UINT32(2u, static_cast<uint32_t>(doc_batch["samples"].size()));
    TEST_ASSERT_EQUAL_UINT32(1042u, doc_batch["samples"][0]["seq"].as<uint32_t>());
    TEST_ASSERT_EQUAL_UINT32(1043u, doc_batch["samples"][1]["seq"].as<uint32_t>());
    TEST_ASSERT_TRUE(doc_batch["samples"][0]["type"].isNull());
}

// ---------------------------------------------------------------------------
// Command parser (all 5 commands + error cases)
// ---------------------------------------------------------------------------
void test_parse_all_five_commands() {
    ParsedCommand c1 = parse_command_json("{\"cmd\":\"tare\",\"samples\":20}");
    TEST_ASSERT_EQUAL(CommandType::Tare, c1.type);
    TEST_ASSERT_EQUAL_UINT16(20u, c1.samples);

    // Default samples when omitted
    ParsedCommand c1_def = parse_command_json("{\"cmd\":\"tare\"}");
    TEST_ASSERT_EQUAL(CommandType::Tare, c1_def.type);
    TEST_ASSERT_EQUAL_UINT16(20u, c1_def.samples);

    ParsedCommand c2 = parse_command_json("{\"cmd\":\"calibrate\",\"known_weight_g\":500.0,\"samples\":25}");
    TEST_ASSERT_EQUAL(CommandType::Calibrate, c2.type);
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 500.0, c2.known_weight_g);
    TEST_ASSERT_EQUAL_UINT16(25u, c2.samples);

    // Integer known_weight_g accepted as numeric
    ParsedCommand c2_int = parse_command_json("{\"cmd\":\"calibrate\",\"known_weight_g\":250}");
    TEST_ASSERT_EQUAL(CommandType::Calibrate, c2_int.type);
    TEST_ASSERT_DOUBLE_WITHIN(1e-6, 250.0, c2_int.known_weight_g);
    TEST_ASSERT_EQUAL_UINT16(20u, c2_int.samples);

    ParsedCommand c3 = parse_command_json(
        "{\"cmd\":\"set_calibration\",\"offset\":838860,\"scale_factor\":420.5,\"save\":true}");
    TEST_ASSERT_EQUAL(CommandType::SetCalibration, c3.type);
    TEST_ASSERT_EQUAL_INT32(838860, c3.offset);
    TEST_ASSERT_FLOAT_WITHIN(1e-4f, 420.5f, c3.scale_factor);
    TEST_ASSERT_TRUE(c3.save);

    ParsedCommand c3_nosave = parse_command_json(
        "{\"cmd\":\"set_calibration\",\"offset\":-1200,\"scale_factor\":-210.25,\"save\":false}");
    TEST_ASSERT_EQUAL(CommandType::SetCalibration, c3_nosave.type);
    TEST_ASSERT_EQUAL_INT32(-1200, c3_nosave.offset);
    TEST_ASSERT_FLOAT_WITHIN(1e-4f, -210.25f, c3_nosave.scale_factor);
    TEST_ASSERT_FALSE(c3_nosave.save);

    ParsedCommand c4 = parse_command_json("{\"cmd\":\"get_status\"}");
    TEST_ASSERT_EQUAL(CommandType::GetStatus, c4.type);

    ParsedCommand c5 = parse_command_json("{\"cmd\":\"ping\"}");
    TEST_ASSERT_EQUAL(CommandType::Ping, c5.type);
}

void test_parse_invalid_commands() {
    TEST_ASSERT_EQUAL(CommandType::Invalid, parse_command_json("").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid, parse_command_json("not json").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid, parse_command_json("[]").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid, parse_command_json("{\"foo\":\"bar\"}").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid, parse_command_json("{\"cmd\":\"reboot\"}").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid, parse_command_json("{\"cmd\":\"tare\",\"samples\":0}").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid, parse_command_json("{\"cmd\":\"tare\",\"samples\":201}").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid,
                      parse_command_json("{\"cmd\":\"calibrate\",\"known_weight_g\":0}").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid,
                      parse_command_json("{\"cmd\":\"calibrate\",\"known_weight_g\":-50}").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid,
                      parse_command_json("{\"cmd\":\"calibrate\",\"known_weight_g\":\"500\"}").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid,
                      parse_command_json("{\"cmd\":\"set_calibration\",\"offset\":100,\"scale_factor\":0}").type);
    TEST_ASSERT_EQUAL(CommandType::Invalid,
                      parse_command_json("{\"cmd\":\"set_calibration\",\"offset\":100.5,\"scale_factor\":420.5}").type);
}

int main(int, char**) {
    UNITY_BEGIN();
    RUN_TEST(test_median3_rejects_single_bit_spike);
    RUN_TEST(test_median3_reset_and_warmup);
    RUN_TEST(test_median3_optional_ema_smoothing);
    RUN_TEST(test_calibrator_tare_and_known_weight);
    RUN_TEST(test_calibrator_rejects_invalid_inputs);
    RUN_TEST(test_calibrator_zero_scale_guard_in_conversion);
    RUN_TEST(test_calibration_crc32_roundtrip_and_corruption);
    RUN_TEST(test_rate_estimator_10hz_80hz_and_wraparound);
    RUN_TEST(test_serialize_sample_json);
    RUN_TEST(test_serialize_status_json_wifi_and_serial);
    RUN_TEST(test_serialize_status_json_wifi_ap);
    RUN_TEST(test_select_wifi_mode_policy);
    RUN_TEST(test_softap_has_valid_wpa2_password);
    RUN_TEST(test_serialize_ack_and_http_ingest_json);
    RUN_TEST(test_parse_all_five_commands);
    RUN_TEST(test_parse_invalid_commands);
    return UNITY_END();
}
