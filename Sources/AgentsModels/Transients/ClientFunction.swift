/// A display function identified by the part's name, with arguments decoded from its value.
public enum ClientFunction: Sendable, Hashable {
    case showWeather(WeatherReport)
    case custom(name: String, arguments: JSONValue)

    package static let showWeatherName = "showWeather"

    public var name: String {
        switch self {
        case .showWeather: Self.showWeatherName
        case .custom(let name, _): name
        }
    }
}
