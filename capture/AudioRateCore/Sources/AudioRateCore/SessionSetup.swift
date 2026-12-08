// The minimal in-app part of the session sheet (Lab Session Runbook §6). Codes only, never names.
import Foundation

public enum PhoneRole: String, Codable, CaseIterable { case A, B, C }

public enum Placement: String, Codable, CaseIterable {
    case boom, earpods, handlebarMount = "handlebar_mount", pocket, desk   // earpods: USB-C EarPods, cable clipped at the collar
}

public enum SessionMicrophone: String, CaseIterable {
    case iPhone = "iPhone microphone"
    case earPods = "Wired EarPods"
    case external = "Wired / USB boom"

    public var placements: [Placement] {
        switch self {
        case .iPhone: return [.desk, .handlebarMount, .pocket]
        case .earPods: return [.earpods]
        case .external: return [.boom]
        }
    }

    public func matches(portType: String, portName: String) -> Bool {
        let external = portType == "MicrophoneWired" || portType == "USBAudio"
        let earPods = portName.localizedCaseInsensitiveContains("EarPods")
        switch self {
        case .iPhone: return portType == "MicrophoneBuiltIn"
        case .earPods: return external && earPods
        case .external: return external && !earPods
        }
    }
}

public struct SessionSetup: Codable, Equatable {
    public var participantCode: String
    public var phoneRole: PhoneRole
    public var placement: Placement
    public var distanceCm: Double?
    public var experimenter: String
    public var note: String

    public init(participantCode: String, phoneRole: PhoneRole, placement: Placement, distanceCm: Double?, experimenter: String, note: String) {
        self.participantCode = participantCode; self.phoneRole = phoneRole; self.placement = placement
        self.distanceCm = distanceCm; self.experimenter = experimenter; self.note = note
    }

    // Store the placement as before. The input choice and placement describe the same setup.
    public var microphone: SessionMicrophone {
        get {
            switch placement {
            case .boom: return .external
            case .earpods: return .earPods
            case .desk, .handlebarMount, .pocket: return .iPhone
            }
        }
        set {
            if !newValue.placements.contains(placement), let defaultPlacement = newValue.placements.first {
                placement = defaultPlacement
            }
        }
    }

    private static let codeRe = try! NSRegularExpression(pattern: #"^(TEST|P\d\d)$"#)
    private static let initialsRe = try! NSRegularExpression(pattern: #"^[A-Za-z]{1,4}$"#)
    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    public func validate() -> [String] {
        var problems: [String] = []
        if !Self.matches(Self.codeRe, participantCode) { problems.append("participant code must be TEST or Pxx") }
        if !Self.matches(Self.initialsRe, experimenter) { problems.append("experimenter must be 1–4 initials") }
        if let d = distanceCm, !(0...500).contains(d) { problems.append("distance must be 0–500 cm") }
        return problems
    }
}
