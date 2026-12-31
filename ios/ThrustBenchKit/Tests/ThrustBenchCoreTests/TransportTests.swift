import Foundation
import Testing
@testable import ThrustBenchCore

@Test func wireProtocolParsesDeviceMessages() throws {
    let sampleJson = """
    {
      "type": "sample",
      "device_id": "esp8266-thrust-01",
      "seq": 1042,
      "device_ms": 48250,
      "raw": 842150,
      "thrust_g": 412.35,
      "thrust_n": 4.0438,
      "rate_hz": 80.0,
      "tared": true
    }
    """
    let parsedSample = try WireProtocol.parseDeviceMessage(sampleJson)
    guard case .sample(let sample) = parsedSample else {
        Issue.record("Expected .sample")
        return
    }
    #expect(sample.deviceId == "esp8266-thrust-01")
    #expect(sample.seq == 1042)
    #expect(sample.deviceMs == 48250)
    #expect(sample.raw == 842150)
    #expect(abs(sample.thrustG - 412.35) < 0.001)
    #expect(sample.tared == true)

    let statusJson = """
    {
      "type": "status",
      "device_id": "esp8266-thrust-01",
      "fw_version": "1.0.0",
      "offset": 838860,
      "scale_factor": 420.5,
      "tared": true,
      "hx711_ready": true,
      "transport": "wifi",
      "rssi": -58
    }
    """
    let parsedStatus = try WireProtocol.parseDeviceMessage(statusJson)
    guard case .status(let status) = parsedStatus else {
        Issue.record("Expected .status")
        return
    }
    #expect(status.offset == 838860)
    #expect(status.rssi == -58)

    let ackJson = """
    {
      "type": "ack",
      "device_id": "esp8266-thrust-01",
      "cmd": "tare",
      "ok": true,
      "offset": 838860,
      "scale_factor": 420.5,
      "message": "Tare completed"
    }
    """
    let parsedAck = try WireProtocol.parseDeviceMessage(ackJson)
    guard case .ack(let ack) = parsedAck else {
        Issue.record("Expected .ack")
        return
    }
    #expect(ack.cmd == "tare")
    #expect(ack.ok)
}

@Test func wireProtocolSerializesAndClampsCommands() throws {
    let clampedHigh = try WireProtocol.serializeCommand(cmd: "tare", samples: 500)
    let highObj = try JSONSerialization.jsonObject(with: Data(clampedHigh.utf8)) as? [String: Any]
    #expect((highObj?["samples"] as? Int) == 200)
    #expect((highObj?["cmd"] as? String) == "tare")

    let clampedLow = try WireProtocol.serializeCommand(cmd: "calibrate", samples: 0, knownWeightG: 500.0)
    let lowObj = try JSONSerialization.jsonObject(with: Data(clampedLow.utf8)) as? [String: Any]
    #expect((lowObj?["samples"] as? Int) == 1)
    #expect((lowObj?["known_weight_g"] as? Double) == 500.0)
}

@Test func wireProtocolParsesHttpIngestAndLiveWsEvents() throws {
    let ingestJson = """
    {
      "device_id": "esp8266-thrust-01",
      "samples": [
        {
          "seq": 1042,
          "device_ms": 48250,
          "raw": 842150,
          "thrust_g": 412.35,
          "thrust_n": 4.0438,
          "rate_hz": 80.0,
          "tared": true
        }
      ]
    }
    """
    let batch = try WireProtocol.parseHttpIngestRequest(Data(ingestJson.utf8))
    #expect(batch.deviceId == "esp8266-thrust-01")
    #expect(batch.samples.count == 1)
    #expect(batch.samples[0].seq == 1042)

    let liveSampleJson = """
    {
      "type": "sample",
      "run_id": 7,
      "sample": {
        "device_id": "esp8266-thrust-01",
        "seq": 1042,
        "device_ms": 48250,
        "live_elapsed_s": 12.45,
        "elapsed_s": null,
        "server_ts": 1767107100.12,
        "raw": 842150,
        "thrust_g": 412.35,
        "thrust_n": 4.0438,
        "thrust_kgf": 0.41235,
        "rate_hz": 80.0,
        "tared": true,
        "transport": "wifi"
      }
    }
    """
    let event = try WireProtocol.parseLiveWsEvent(liveSampleJson)
    guard case .sample(let runId, let sample) = event else {
        Issue.record("Expected .sample LiveWsEvent")
        return
    }
    #expect(runId == 7)
    #expect(abs(sample.elapsedS - 12.45) < 0.001)
}

@Test func standaloneWifiHubHttpIngestAndWebSocketRoundtrip() async throws {
    actor Collector {
        var samples: [DeviceSampleMsg] = []
        var statuses: [DeviceStatusMsg] = []

        func addSample(_ s: DeviceSampleMsg) { samples.append(s) }
        func addStatus(_ s: DeviceStatusMsg) { statuses.append(s) }
        func counts() -> (Int, Int) { (samples.count, statuses.count) }
    }

    let collector = Collector()
    let hub = StandaloneWifiHub()
    hub.onSample = { sample in
        await collector.addSample(sample)
    }
    hub.onStatus = { status in
        await collector.addStatus(status)
    }
    hub.onIngestBatch = { batch in
        for s in batch.samples {
            await collector.addSample(s)
        }
        return (batch.samples.count, 42)
    }

    let port = try hub.start(port: 0)
    defer { hub.stop() }
    #expect(port > 0)

    // 1. Test GET /api/v1/health
    let healthUrl = URL(string: "http://127.0.0.1:\(port)/api/v1/health")!
    let (healthData, healthResp) = try await URLSession.shared.data(from: healthUrl)
    #expect((healthResp as? HTTPURLResponse)?.statusCode == 200)
    let healthObj = try JSONSerialization.jsonObject(with: healthData) as? [String: Any]
    #expect((healthObj?["status"] as? String) == "ok")

    // 2. Test POST /api/v1/ingest
    let ingestUrl = URL(string: "http://127.0.0.1:\(port)/api/v1/ingest")!
    var ingestReq = URLRequest(url: ingestUrl)
    ingestReq.httpMethod = "POST"
    ingestReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
    ingestReq.httpBody = Data("""
    {
      "device_id": "esp-http-01",
      "samples": [
        { "seq": 1, "device_ms": 100, "raw": 840000, "thrust_g": 150.0, "thrust_n": 1.471, "rate_hz": 80.0, "tared": true }
      ]
    }
    """.utf8)
    let (ingestData, ingestResp) = try await URLSession.shared.data(for: ingestReq)
    #expect((ingestResp as? HTTPURLResponse)?.statusCode == 200)
    let ingestObj = try JSONSerialization.jsonObject(with: ingestData) as? [String: Any]
    #expect((ingestObj?["accepted"] as? Int) == 1)
    #expect((ingestObj?["active_run_id"] as? Int) == 42)

    // 3. Test WS /ws/device: status + sample + tare command + ack
    let wsUrl = URL(string: "ws://127.0.0.1:\(port)/ws/device")!
    let wsTask = URLSession.shared.webSocketTask(with: wsUrl)
    wsTask.resume()
    defer { wsTask.cancel(with: .normalClosure, reason: nil) }

    let statusText = """
    {"type":"status","device_id":"esp-ws-01","fw_version":"1.0.0","offset":838860,"scale_factor":420.5,"tared":true,"hx711_ready":true,"transport":"wifi","rssi":-55}
    """
    try await wsTask.send(.string(statusText))

    let sampleText = """
    {"type":"sample","device_id":"esp-ws-01","seq":2,"device_ms":200,"raw":841000,"thrust_g":250.0,"thrust_n":2.4517,"rate_hz":80.0,"tared":true}
    """
    try await wsTask.send(.string(sampleText))

    // Give the hub loop a moment to register the deviceId before sending tare.
    try await Task.sleep(for: .milliseconds(100))

    // Listen on the client side for the tare command and reply with an ack.
    let deviceResponder = Task {
        let msg = try await wsTask.receive()
        if case .string(let cmdJson) = msg,
           let cmdDict = try JSONSerialization.jsonObject(with: Data(cmdJson.utf8)) as? [String: Any],
           (cmdDict["cmd"] as? String) == "tare" {
            let ackText = """
            {"type":"ack","device_id":"esp-ws-01","cmd":"tare","ok":true,"offset":839000,"scale_factor":420.5,"message":"Tare completed"}
            """
            try await wsTask.send(.string(ackText))
            return true
        }
        return false
    }

    let acks = try await hub.sendCommand(cmd: "tare", samples: 20, deviceId: "esp-ws-01", timeoutSeconds: 4.0)
    let responderMatched = try await deviceResponder.value
    #expect(responderMatched)
    #expect(acks.count == 1)
    #expect(acks[0].ok)
    #expect(acks[0].offset == 839000)

    let (sampleCount, statusCount) = await collector.counts()
    #expect(sampleCount == 2)
    #expect(statusCount == 1)
}
