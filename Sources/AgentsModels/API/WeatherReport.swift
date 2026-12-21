import Foundation

/// Arguments of the showWeather client function. Temperatures are in °C and wind speed in km/h.
public struct WeatherReport: APIModel, Hashable {
    public var city: String
    public var country: String?
    public var condition: String?
    public var icon: String?
    public var temperature: Double
    public var feelsLike: Double?
    public var humidity: Int?
    public var windSpeed: Double?
    /// Local time as reported by the provider, without a time zone.
    public var observedAt: String?

    public init(
        city: String, country: String? = nil, condition: String? = nil, icon: String? = nil,
        temperature: Double, feelsLike: Double? = nil, humidity: Int? = nil,
        windSpeed: Double? = nil, observedAt: String? = nil
    ) {
        self.city = city
        self.country = country
        self.condition = condition
        self.icon = icon
        self.temperature = temperature
        self.feelsLike = feelsLike
        self.humidity = humidity
        self.windSpeed = windSpeed
        self.observedAt = observedAt
    }
}
