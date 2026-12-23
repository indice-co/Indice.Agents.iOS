/// A display function identified by the part's name, with arguments decoded from its value.
public enum ClientFunction: Sendable, Hashable {
    /// A case-sensitive display function name paired with its argument type.
    public struct Name<Arguments: Decodable & Sendable>:
        RawRepresentable,
        ExpressibleByStringLiteral,
        Hashable,
        Sendable
    {
        public let rawValue: String

        public init(rawValue: String) {
            self.rawValue = rawValue
        }

        public init(stringLiteral value: String) {
            self.init(rawValue: value)
        }
    }

    case showWeather(WeatherReport)
    case custom(name: String, arguments: JSONValue)

    package static let showWeatherName = Name<WeatherReport>.showWeather.rawValue

    public var name: String {
        switch self {
        case .showWeather: Self.showWeatherName
        case .custom(let name, _): name
        }
    }
}

public extension ClientFunction.Name<WeatherReport> {
    static let showWeather: Self = "showWeather"
}
