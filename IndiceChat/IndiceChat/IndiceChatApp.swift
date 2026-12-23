import SwiftUI
import AgentsUI
import AgentsModels

@main
struct IndiceChatApp: App {
    
    @StateObject private var state = AppState()
    
    var body: some Scene {
        WindowGroup {
            NavigatorWrapper {
                // LoginView()
                AgentsHostScreen(client: state.client.agents)
                    .agentsClientFunction(.showWeather) { weather in
                        WeatherReportView(weather: weather)
                    }
            }
            .presentPropagatedErrors()
            .applyLoadingState()
            // .presentingAgentsUI(.init(client: state.client.agents))
            .environmentObject(state)
        }
    }
}


struct WeatherReportView: View {
    
    let weather: WeatherReport
    
    var body: some View {
        VStack {
            Header()
                .padding(.bottom)
                .frame(maxWidth: .infinity, alignment: .leading)
            
            CurrentInfo()
            
            Divider()
            
            HStack {
                if let value = weather.feelsLike {
                    Item("Feels like", value: value, unit: UnitTemperature.celsius)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                
                if let value = weather.humidity {
                    Item("Humidity", value: Double(value) / 100, formatter: {
                        $0.formatted(.percent)
                    })
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                
                if let value = weather.windSpeed {
                    Item("Wind", value: value, unit: UnitSpeed.kilometersPerHour)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.vertical)
        }
        .padding()
        .background(in: .rect(cornerRadius: 12))
        .compositingGroup()
        .shadow(radius: 4, y: 2)
    }
    
    
    private func Header() -> some View {
        VStack(alignment: .leading) {
            Text(weather.cityAndCountry)
                
            if let condition = weather.condition {
                Text(condition).foregroundStyle(.secondary)
            }
        }
    }
    
    private func CurrentInfo() -> some View {
        HStack {
            weather.WeatherIcon()
            
            let temp = Measurement(
                value: weather.temperature,
                unit: UnitTemperature.celsius)
            Text(temp.formatted(.measurement(width: .narrow)))
            
            Spacer()
        }
        .font(.title)
    }
    
    private func Item(_ title: String, value: Double, unit: some Dimension) -> some View {
        Item(title, value: value, formatter: {
            Measurement(value: $0, unit: unit)
                .formatted(.measurement(
                    width: .abbreviated,
                    usage: .asProvided))
        })
    }
    
    private func Item(_ title: String, value: Double, formatter: (Double) -> String)-> some View {
        VStack(alignment: .leading) {
            Text(title)
                .font(.subheadline)
            
            Text(formatter(value))
                .font(.title3.weight(.thin))
        }
    }
}


private extension WeatherReport {
    var cityAndCountry: String {
        [city, country]
            .compactMap(\.self)
            .joined(separator: ", ")
    }
    
    func WeatherIcon() -> some View {
        switch icon {
        case "sun": Image(systemName: "sun.max.fill")
        case "moon": Image(systemName: "moon.fill")
        case "fog": Image(systemName: "cloud.fog.fill")
        case "storm": Image(systemName: "cloud.bolt.fill")
        case "snow": Image(systemName: "cloud.snow.fill")
        case "rain": Image(systemName: "cloud.rain.fill")
        default: Image(systemName: "cloud.fill")
        }
    }
    
}
