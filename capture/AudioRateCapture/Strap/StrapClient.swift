// The one PolarBleApi in the app. Connect/disconnect are independent of recording;
// HR streams from connect (live contact check); ECG/ACC stream only while recording and
// are cancelled FIRST on stop and before disconnect (H10 known issue #2: an unterminated
// stream keeps the H10 on until the battery dies). Every row: phone arrival host time;
// ECG/ACC rows: the Polar timestamp too. Feature calls only after bleSdkFeatureReady.
import CoreBluetooth
import Foundation
import PolarBleSdk
import AudioRateCore

final class StrapClient {
    enum State: Equatable { case idle, seeking, connecting, connected, ready, failed(String) }
    struct FoundStrap: Equatable, Identifiable { let id: String; let name: String; var rssi: Int }
    static let deviceNamePrefix = "Polar H10"

    private(set) var state: State = .idle {
        didSet { let s = state; DispatchQueue.main.async { [weak self] in self?.onStateChange?(s) } }
    }
    var isReady: Bool { state == .ready }
    var onStateChange: ((State) -> Void)?
    var onHeartRate: ((Int, Bool, Bool) -> Void)?   // hr, H10 contact flag, packet carried RR
    var onError: ((String) -> Void)?
    var onFound: (([FoundStrap]) -> Void)?   // main queue; the current scan results, strongest first
    /// Display only: each ECG packet's Polar timestamps and µV values (stream thread).
    var onEcgPacket: (([UInt64], [Int32]) -> Void)?
    private(set) var batteryPercent: Int?
    private(set) var deviceInfo: [String: String] = [:]
    /// Panel text while `.connected`: which of the three needed features have arrived (StrapReadiness).
    var featuresWaitingText: String { StrapReadiness.waitingText(ready: Set(readyFeatures.map { String(describing: $0) })) }
    /// Diagnostics: iOS Bluetooth authorization for this app, the SDK's power state, and its last log lines.
    var bluetoothAuthorization: String {
        switch CBManager.authorization {
        case .allowedAlways: return "allowed"
        case .denied: return "DENIED — Settings › AudioRate Capture › Bluetooth"
        case .restricted: return "restricted"
        case .notDetermined: return "not determined (no prompt yet)"
        @unknown default: return "unknown"
        }
    }
    private(set) var bluetoothPoweredOn: Bool?
    private(set) var recentLog: [String] = []
    var onDiagnostics: (() -> Void)?   // main queue; fires when power state or log changes

    private var api: PolarBleApi   // var: the protocol existential has settable observer properties
    private let observers: Observers
    private var deviceId = ""
    private var deviceName: String?
    private var readyFeatures = Set<PolarBleSdkFeature>()
    private var readySetupStarted = false
    private var seekTask: Task<Void, Never>?
    private var found: [FoundStrap] = []
    private var hrTask: Task<Void, Never>?
    private var ecgTask: Task<Void, Never>?
    private var accTask: Task<Void, Never>?

    private let writeQueue = DispatchQueue(label: "com.cleanpxe.audiorate.strap.write")
    private var rrWriter: CSVWriter?, ecgWriter: CSVWriter?, accWriter: CSVWriter?
    private var isRecording = false                    // writeQueue only
    private var rr = StrapRRAccumulator()               // writeQueue only
    private var ecgAcc = StrapStreamAccumulator()       // writeQueue only
    private var accAcc = StrapStreamAccumulator()       // writeQueue only
    private var ecgRecord: StreamSettingsRecord?
    private var accRecord: StreamSettingsRecord?
    private var ecgSetting: PolarSensorSetting?
    private var accSetting: PolarSensorSetting?
    private var localTimeSetUnixNs: UInt64?
    private var localTimeReadbackUnixNs: UInt64?
    private var disconnects = 0
    private var setupWarnings: [String] = []

    init() {
        api = PolarBleApiDefaultImpl.polarImplementation(DispatchQueue.main, features: [
            .feature_hr, .feature_polar_online_streaming, .feature_device_info,
            .feature_battery_info, .feature_polar_device_time_setup,
        ])
        observers = Observers()
        observers.owner = self
        api.observer = observers
        api.deviceFeaturesObserver = observers
        api.deviceInfoObserver = observers
        api.powerStateObserver = observers
        api.logger = observers
    }

    // Called on main (the observer adapter hops there).
    fileprivate func power(_ on: Bool) {
        bluetoothPoweredOn = on
        onDiagnostics?()
    }

    fileprivate func log(_ line: String) {
        recentLog.append(line)
        if recentLog.count > 12 { recentLog.removeFirst(recentLog.count - 12) }
        onDiagnostics?()
    }

    deinit { cancelAllStreams() }

    // MARK: Seek

    /// Scans for straps whose BLE name starts with "Polar H10" and reports them as they appear.
    func seek() {
        switch state {
        case .idle, .seeking, .failed: startSeek()
        case .connecting, .connected, .ready: return   // already have a strap
        }
    }

    private func startSeek() {
        seekTask?.cancel()
        found.removeAll()
        DispatchQueue.main.async { [weak self] in self?.onFound?([]) }
        state = .seeking
        seekTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await info in api.searchForDevice(withRequiredDeviceNamePrefix: Self.deviceNamePrefix) {
                    let strap = FoundStrap(id: info.deviceId, name: info.name, rssi: info.rssi)
                    DispatchQueue.main.async { [weak self] in   // `found` is mutated on main only
                        guard let self else { return }
                        if let i = self.found.firstIndex(where: { $0.id == strap.id }) { self.found[i].rssi = strap.rssi } else { self.found.append(strap) }
                        self.onFound?(self.found.sorted { $0.rssi > $1.rssi })
                    }
                }
            } catch {
                if !Task.isCancelled {
                    let msg = Self.describe(error)
                    DispatchQueue.main.async { [weak self] in self?.state = .failed("seek: \(msg)") }
                }
            }
        }
    }

    func stopSeek() {
        seekTask?.cancel(); seekTask = nil
        if state == .seeking { state = .idle }
    }

    // MARK: Connection

    func connect(deviceId: String) {
        let id = deviceId.trimmingCharacters(in: .whitespaces).uppercased()
        guard !id.isEmpty else { state = .failed("empty device ID"); return }
        seekTask?.cancel(); seekTask = nil
        self.deviceId = id
        readyFeatures.removeAll(); readySetupStarted = false
        state = .connecting
        do { try api.connectToDevice(id) } catch { state = .failed("connect: \(Self.describe(error))") }
    }

    func disconnect() {
        seekTask?.cancel(); seekTask = nil
        cancelAllStreams()
        if !deviceId.isEmpty { try? api.disconnectFromDevice(deviceId) }
        state = .idle
    }

    private func cancelAllStreams() {
        ecgTask?.cancel(); accTask?.cancel(); hrTask?.cancel()
        ecgTask = nil; accTask = nil; hrTask = nil
    }

    // Observer callbacks (main queue, per the api's DispatchQueue.main)

    fileprivate func deviceConnected(_ info: PolarDeviceInfo) {
        deviceName = info.name
        state = .connected
    }

    fileprivate func deviceDisconnected(_ info: PolarDeviceInfo, reason: String) {
        cancelAllStreams()
        writeQueue.sync { if isRecording { disconnects += 1 } }
        readyFeatures.removeAll(); readySetupStarted = false
        state = .idle
        report("strap disconnected: \(reason)")
    }

    fileprivate func featureReady(_ feature: PolarBleSdkFeature) {
        readyFeatures.insert(feature)
        onDiagnostics?()
        let needed: Set<PolarBleSdkFeature> = [.feature_hr, .feature_polar_online_streaming, .feature_polar_device_time_setup]
        if needed.isSubset(of: readyFeatures), !readySetupStarted {
            readySetupStarted = true
            Task { await self.onReady() }
        }
    }

    /// The SDK's verdict when it stops waiting (its own timeout or a disconnect): which requested features came up
    /// and which it declared unavailable. Before 2026-10-11 this was left at the protocol's empty default, so a
    /// strap held by another phone left the panel on "waiting for features…" forever (Ray's phone, iOS 26).
    fileprivate func featuresReadiness(ready: [PolarBleSdkFeature], unavailable: [PolarBleSdkFeature]) {
        guard state == .connected, !readySetupStarted else { return }   // only a stall is news; .ready already moved on
        if let text = StrapReadiness.failureText(ready: ready.map { String(describing: $0) }, unavailable: unavailable.map { String(describing: $0) }) {
            log("features readiness: ready \(ready) unavailable \(unavailable)")
            state = .failed(text)
        }
    }

    fileprivate func battery(_ level: UInt) { batteryPercent = Int(level) }
    fileprivate func dis(key: String, value: String) { deviceInfo[key] = value }

    /// Serialised device setup (one call at a time, per the SDK rules): clock, settings, HR stream.
    /// Clock problems are warnings (recorded in the summary); settings failures are fatal.
    private func onReady() async {
        let id = deviceId
        setupWarnings.removeAll()
        do {
            try await api.setLocalTime(id, time: Date(), zone: .current)
            localTimeSetUnixNs = UInt64(Date().timeIntervalSince1970 * 1e9)
        } catch {
            setupWarnings.append("setLocalTime: \(Self.describe(error))")
            log("setLocalTime failed: \(Self.describe(error))")
        }
        do {
            // Not supported on the H10 file system (PolarBleApiImpl.getLocalTime throws operationNotSupported).
            let readback = try await api.getLocalTime(id)
            localTimeReadbackUnixNs = UInt64(readback.timeIntervalSince1970 * 1e9)
        } catch let e as PolarErrors {
            if case .operationNotSupported = e { setupWarnings.append("getLocalTime: not supported on this device (H10)") }
            else { setupWarnings.append("getLocalTime: \(Self.describe(e))") }
        } catch {
            setupWarnings.append("getLocalTime: \(Self.describe(error))")
        }
        do {
            let ecgOffered = try await api.requestStreamSettings(id, feature: .ecg)
            let ecgChosen = StreamSettingsRecord.chooseMax(offered: Self.record(ecgOffered))
            ecgRecord = StreamSettingsRecord(offered: Self.record(ecgOffered), chosen: ecgChosen)
            ecgSetting = try Self.polarSetting(ecgChosen)

            let accOffered = try await api.requestStreamSettings(id, feature: .acc)
            let accChosen = StreamSettingsRecord.chooseAcc(offered: Self.record(accOffered))
            accRecord = StreamSettingsRecord(offered: Self.record(accOffered), chosen: accChosen)
            accSetting = try Self.polarSetting(accChosen)
        } catch {
            state = .failed("settings: \(Self.describe(error))")
            return
        }
        startHrStream()
        if !setupWarnings.isEmpty { report("strap setup warnings: " + setupWarnings.joined(separator: " · ")) }
        state = .ready
    }

    // MARK: Settings mapping

    private static let keyNames: [PolarSensorSetting.SettingType: String] = [
        .sampleRate: "sample_rate", .resolution: "resolution", .range: "range", .rangeMilliunit: "range_milliunit", .channels: "channels",
    ]

    static func record(_ s: PolarSensorSetting) -> [String: [UInt32]] {
        var out: [String: [UInt32]] = [:]
        for (type, values) in s.settings { out[keyNames[type] ?? "unknown_\(type.rawValue)"] = values.sorted() }
        return out
    }

    static func polarSetting(_ chosen: [String: UInt32]) throws -> PolarSensorSetting {
        var map: [PolarSensorSetting.SettingType: UInt32] = [:]
        for (type, name) in keyNames { if let v = chosen[name] { map[type] = v } }
        return try PolarSensorSetting(map)
    }

    // MARK: Streams

    private func startHrStream() {
        hrTask?.cancel()
        let id = deviceId
        hrTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await packet in api.startHrStreaming(id) {
                    let arrival = HostClock.nowNanoseconds()
                    for s in packet {
                        let hr = Int(s.hr), contact = s.contactStatus, rrs = s.rrsMs
                        let hasRR = !rrs.isEmpty
                        DispatchQueue.main.async { [weak self] in self?.onHeartRate?(hr, contact, hasRR) }
                        self.writeQueue.async { [weak self] in
                            guard let self, self.isRecording, let w = self.rrWriter else { return }
                            self.rr.add(rrsMs: rrs, contact: contact)
                            let rows = rrs.isEmpty ? [[String(arrival), String(hr), "", contact ? "1" : "0"]]
                                                   : rrs.map { [String(arrival), String(hr), String($0), contact ? "1" : "0"] }
                            for row in rows { self.tryWrite(w, row) }
                        }
                    }
                }
            } catch {
                if !Task.isCancelled { self.report("hr stream: \(Self.describe(error))") }
            }
        }
    }

    func startRecording(bundleURL: URL) throws {
        guard isReady, let ecgSetting, let accSetting else {
            throw CaptureError.engineStartFailed("strap not ready")
        }
        let id = deviceId
        do {
            let rrW = try CSVWriter(url: bundleURL.appendingPathComponent(BundlePaths.rrFileName), header: ["arrival_host_ns", "hr", "rr_ms", "contact"])
            let ecgW = try CSVWriter(url: bundleURL.appendingPathComponent(BundlePaths.ecgFileName), header: ["arrival_host_ns", "polar_ts_ns", "uv"])
            let accW = try CSVWriter(url: bundleURL.appendingPathComponent(BundlePaths.accFileName), header: ["arrival_host_ns", "polar_ts_ns", "x_mg", "y_mg", "z_mg"])
            writeQueue.sync {
                rrWriter = rrW; ecgWriter = ecgW; accWriter = accW
                rr = StrapRRAccumulator(); ecgAcc = StrapStreamAccumulator(); accAcc = StrapStreamAccumulator()
                disconnects = 0
                isRecording = true
            }
        } catch {
            throw CaptureError.writeFailed("strap csv: \(error.localizedDescription)")
        }

        ecgTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await packet in api.startEcgStreaming(id, settings: ecgSetting) {
                    let arrival = HostClock.nowNanoseconds()
                    self.onEcgPacket?(packet.map(\.timeStamp), packet.map(\.voltage))
                    self.writeQueue.async { [weak self] in
                        guard let self, self.isRecording, let w = self.ecgWriter else { return }
                        self.ecgAcc.add(packetArrivalNs: arrival, sampleTsNs: packet.map(\.timeStamp))
                        for s in packet { self.tryWrite(w, [String(arrival), String(s.timeStamp), String(s.voltage)]) }
                    }
                }
                self.writeQueue.async { [weak self] in if self?.isRecording == true { self?.ecgAcc.endedEarly = true } }
            } catch {
                let msg = Self.describe(error)
                self.writeQueue.async { [weak self] in self?.ecgAcc.endedEarly = true; self?.ecgAcc.lastError = msg }
                if !Task.isCancelled { self.report("ecg stream: \(msg)") }
            }
        }
        accTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await packet in api.startAccStreaming(id, settings: accSetting) {
                    let arrival = HostClock.nowNanoseconds()
                    self.writeQueue.async { [weak self] in
                        guard let self, self.isRecording, let w = self.accWriter else { return }
                        self.accAcc.add(packetArrivalNs: arrival, sampleTsNs: packet.map(\.timeStamp))
                        for s in packet { self.tryWrite(w, [String(arrival), String(s.timeStamp), String(s.x), String(s.y), String(s.z)]) }
                    }
                }
                self.writeQueue.async { [weak self] in if self?.isRecording == true { self?.accAcc.endedEarly = true } }
            } catch {
                let msg = Self.describe(error)
                self.writeQueue.async { [weak self] in self?.accAcc.endedEarly = true; self?.accAcc.lastError = msg }
                if !Task.isCancelled { self.report("acc stream: \(msg)") }
            }
        }
    }

    /// Cancels ECG/ACC first (known issue #2), closes the CSVs, returns the summary. HR keeps streaming.
    func stopRecording() -> StrapSummary? {
        ecgTask?.cancel(); accTask?.cancel()
        ecgTask = nil; accTask = nil
        var summary: StrapSummary?
        writeQueue.sync {
            guard isRecording else { return }
            isRecording = false
            for w in [rrWriter, ecgWriter, accWriter] { try? w?.close() }
            rrWriter = nil; ecgWriter = nil; accWriter = nil
            summary = StrapSummary(deviceId: deviceId, name: deviceName, batteryPercent: batteryPercent, deviceInfo: deviceInfo,
                                   localTimeSetUnixNs: localTimeSetUnixNs, localTimeReadbackUnixNs: localTimeReadbackUnixNs,
                                   ecg: ecgRecord, acc: accRecord, rr: rr.stats(), ecgStats: ecgAcc.stats(), accStats: accAcc.stats(),
                                   disconnects: disconnects,
                                   files: [BundlePaths.rrFileName, BundlePaths.ecgFileName, BundlePaths.accFileName],
                                   setupWarnings: setupWarnings)
        }
        return summary
    }

    private func tryWrite(_ w: CSVWriter, _ row: [String]) {
        do { try w.write(row: row) } catch { report("strap write failed: \(error.localizedDescription)") }
    }

    private func report(_ msg: String) { DispatchQueue.main.async { [weak self] in self?.onError?(msg) } }

    /// PolarErrors' localizedDescription hides the case ("error 12"); print the case and its payload instead.
    static func describe(_ error: Error) -> String {
        if let p = error as? PolarErrors { return "PolarErrors.\(p)" }
        return error.localizedDescription
    }

    // MARK: SDK observer adapter

    private final class Observers: PolarBleApiObserver, PolarBleApiDeviceFeaturesObserver, PolarBleApiDeviceInfoObserver,
                                   PolarBleApiPowerStateObserver, PolarBleApiLogger {
        weak var owner: StrapClient?

        // The SDK delivers these from its own threads (crash 2026-09-24 10:28: three concurrent
        // disInformationReceived calls corrupted a dictionary). Every callback hops to main first,
        // so all StrapClient state mutations happen on one thread.
        private func onMain(_ body: @escaping (StrapClient) -> Void) {
            DispatchQueue.main.async { [weak self] in
                guard let owner = self?.owner else { return }
                body(owner)
            }
        }

        func blePowerOn() { onMain { $0.power(true) } }
        func blePowerOff() { onMain { $0.power(false) } }
        func message(_ str: String) { onMain { $0.log(str) } }
        func deviceConnecting(_ identifier: PolarDeviceInfo) {}
        func deviceConnected(_ identifier: PolarDeviceInfo) { onMain { $0.deviceConnected(identifier) } }
        func deviceDisconnected(_ identifier: PolarDeviceInfo, info: PolarBleDisconnectInfo) {
            let reason = "\(info.reason)"
            onMain { $0.deviceDisconnected(identifier, reason: reason) }
        }
        func bleSdkFeatureReady(_ identifier: String, feature: PolarBleSdkFeature) { onMain { $0.featureReady(feature) } }
        func bleSdkFeaturesReadiness(_ identifier: String, ready: [PolarBleSdkFeature], unavailable: [PolarBleSdkFeature]) {
            onMain { $0.featuresReadiness(ready: ready, unavailable: unavailable) }
        }
        func batteryLevelReceived(_ identifier: String, batteryLevel: UInt) { onMain { $0.battery(batteryLevel) } }
        func batteryChargingStatusReceived(_ identifier: String, chargingStatus: BleBasClient.ChargeState) {}  // H10 has no charger
        func disInformationReceived(_ identifier: String, uuid: CBUUID, value: String) {
            let names: [String: String] = ["2A24": "model_number", "2A25": "serial_number", "2A26": "firmware_revision",
                                           "2A27": "hardware_revision", "2A28": "software_revision", "2A29": "manufacturer"]
            // 2A23 (System ID) arrives as raw bytes; the keys-as-strings callback already gives system_id_hex.
            guard uuid.uuidString != "2A23" else { return }
            let key = names[uuid.uuidString] ?? uuid.uuidString
            let v = value.trimmingCharacters(in: .controlCharacters)
            onMain { $0.dis(key: key, value: v) }
        }
        func disInformationReceivedWithKeysAsStrings(_ identifier: String, key: String, value: String) {
            let k = key.lowercased(), v = value.trimmingCharacters(in: .controlCharacters)
            onMain { $0.dis(key: k, value: v) }
        }
    }
}
