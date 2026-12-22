import CoreLocation
import Foundation

/// Gets a forecast from Open-Meteo for your approximate area and formats it for Pocket.
/// Location is rounded to about 11 km before it leaves the phone.
final class WeatherSync: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var asked: ((CLLocation?) -> Void)?
    private var permission: (() -> Void)?
    var onChange: (() -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    var allowed: Bool { [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus) }
    var undecided: Bool { manager.authorizationStatus == .notDetermined }
    func requestPermission() { manager.requestWhenInUseAuthorization() }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { onChange?() }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) { finish(locations.last) }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { finish(manager.location) }
    private func finish(_ l: CLLocation?) { let done = asked; asked = nil; done?(l) }

    /// Remembers only the rounded area, so Pocket can ask for an update while the app is in the background.
    private struct Area: Codable { let latitude: Double, longitude: Double, name: String }
    private var saved: Area? {
        get { UserDefaults.standard.data(forKey: "wx.area").flatMap { try? JSONDecoder().decode(Area.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "wx.area") }
    }
    func forget() { UserDefaults.standard.removeObject(forKey: "wx.area") }

    @MainActor func forecast(fahrenheit: Bool, foreground: Bool) async -> String? {
        if foreground, allowed, asked == nil {
            let location = await withCheckedContinuation { (c: CheckedContinuation<CLLocation?, Never>) in
                asked = { c.resume(returning: $0) }
                manager.requestLocation()
            }
            if let c = location?.coordinate {
                let lat = (c.latitude * 10).rounded() / 10, lon = (c.longitude * 10).rounded() / 10
                let place = try? await CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude)).first
                saved = Area(latitude: lat, longitude: lon, name: place?.locality ?? place?.administrativeArea ?? "Your area")
            }
        }
        guard let area = saved, let url = Self.url(area.latitude, area.longitude, fahrenheit),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Self.message(data, place: area.name, fahrenheit: fahrenheit)
    }

    static func url(_ lat: Double, _ lon: Double, _ fahrenheit: Bool) -> URL? {
        var u = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
        u?.queryItems = [
            ("latitude", "\(lat)"), ("longitude", "\(lon)"),
            ("current", "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code"),
            ("hourly", "temperature_2m,weather_code,precipitation_probability"),
            ("daily", "temperature_2m_max,temperature_2m_min,weather_code,precipitation_probability_max"),
            ("temperature_unit", fahrenheit ? "fahrenheit" : "celsius"), ("wind_speed_unit", fahrenheit ? "mph" : "kmh"),
            ("timezone", "auto"), ("forecast_days", "7"), ("forecast_hours", "12"), ("timeformat", "unixtime"),
        ].map { URLQueryItem(name: $0.0, value: $0.1) }
        return u?.url
    }

    private struct Answer: Decodable {
        struct Current: Decodable {
            let time: Int, temperature_2m: Double, apparent_temperature: Double, relative_humidity_2m: Double, wind_speed_10m: Double, weather_code: Int
        }
        struct Hourly: Decodable { let time: [Int], temperature_2m: [Double], weather_code: [Int], precipitation_probability: [Double?] }
        struct Daily: Decodable {
            let time: [Int], temperature_2m_max: [Double], temperature_2m_min: [Double], weather_code: [Int], precipitation_probability_max: [Double?]
        }
        let utc_offset_seconds: Int, current: Current, hourly: Hourly, daily: Daily
    }

    /// Same layout as parse_weather in core/system/weather.cpp.
    static func message(_ data: Data, place: String, fahrenheit: Bool) -> String? {
        guard let a = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
        func whole(_ v: Double) -> Int { Int(v.rounded()) }
        func percent(_ v: Double?) -> Int { min(100, max(0, whole(v ?? 0))) }
        let ascii = (place.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? place)
            .unicodeScalars.filter { (32...126).contains($0.value) }.map(String.init).joined()
        let h = a.hourly, d = a.daily
        let hours = zip(h.time.indices, h.time).prefix(12).compactMap { i, t -> String? in
            guard i < h.temperature_2m.count, i < h.weather_code.count else { return nil }
            let rain = i < h.precipitation_probability.count ? h.precipitation_probability[i] : nil
            return "\((t + a.utc_offset_seconds) / 3600 % 24),\(whole(h.temperature_2m[i])),\(h.weather_code[i]),\(percent(rain))"
        }
        let names = ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"]  // 1 January 1970 was a Thursday
        let days = zip(d.time.indices, d.time).prefix(7).compactMap { i, t -> String? in
            guard i < d.temperature_2m_max.count, i < d.temperature_2m_min.count, i < d.weather_code.count else { return nil }
            let rain = i < d.precipitation_probability_max.count ? d.precipitation_probability_max[i] : nil
            let name = names[(t + a.utc_offset_seconds) / 86400 % 7]
            return "\(name),\(whole(d.temperature_2m_max[i])),\(whole(d.temperature_2m_min[i])),\(d.weather_code[i]),\(percent(rain))"
        }
        guard !hours.isEmpty, !days.isEmpty else { return nil }
        let c = a.current
        let now = "\(whole(c.temperature_2m)),\(whole(c.apparent_temperature)),\(percent(c.relative_humidity_2m)),\(max(0, whole(c.wind_speed_10m))),\(c.weather_code)"
        return ["W1", ascii.isEmpty ? "Your area" : String(ascii.prefix(32)), fahrenheit ? "F" : "C", "\(c.time)", now,
                hours.joined(separator: "|"), days.joined(separator: "|")].joined(separator: "\n")
    }
}
