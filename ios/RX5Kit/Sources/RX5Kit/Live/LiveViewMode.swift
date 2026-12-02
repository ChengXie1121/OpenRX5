/// How the app shows the live picture. Four modes are the recorder's own 3028 layouts; `stacked` is drawn
/// by the app from the front-large PiP frame: front on top (inset covered), the inset enlarged below.
public enum LiveViewMode: String, CaseIterable, Sendable {
    case frontLarge, rearLarge, stacked, frontOnly, rearOnly

    /// The 3028 layout the recorder has to be in for this mode.
    public var requiredLayout: LiveLayout {
        switch self {
        case .frontLarge, .stacked: return .frontLarge
        case .rearLarge: return .rearLarge
        case .frontOnly: return .frontOnly
        case .rearOnly: return .rearOnly
        }
    }

    /// The mode on screen: stacked only when the user chose it and the recorder really sends the
    /// front-large frame; otherwise whatever the recorder reports. Nil when 3028 is unknown.
    public static func resolve(prefersStacked: Bool, device: LiveLayout?) -> LiveViewMode? {
        guard let device else { return nil }
        switch device {
        case .frontLarge: return prefersStacked ? .stacked : .frontLarge
        case .rearLarge: return .rearLarge
        case .frontOnly: return .frontOnly
        case .rearOnly: return .rearOnly
        }
    }
}
