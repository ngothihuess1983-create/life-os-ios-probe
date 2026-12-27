import Foundation
import CoreLocation
import Combine
import SwiftUI

/// 9 sky/weather atmosphere modes matching `Stock.metal`'s `skyPool` shader indices (0...8).
enum SkyWeatherKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case clearDay, clearNight, partlyCloudy, overcast, fog, lightRain, heavyRain, thunderstorm, snow
    var id: String { rawValue }

    var shaderCode: Float {
        switch self {
        case .clearDay: 0
        case .clearNight: 1
        case .partlyCloudy: 2
        case .overcast: 3
        case .fog: 4
        case .lightRain: 5
        case .heavyRain: 6
        case .thunderstorm: 7
        case .snow: 8
        }
    }

    var isHighMotion: Bool {
        switch self {
        case .lightRain, .heavyRain, .thunderstorm, .snow: true
        default: false
        }
    }

    /// True when the sky pool renders a deep dark backdrop even in Light Mode (so calendar cells switch to light ink).
    var isDarkSky: Bool {
        self == .clearNight || self == .thunderstorm
    }

    var title: String {
        switch self {
        case .clearDay: "晴昼"
        case .clearNight: "晴夜"
        case .partlyCloudy: "多云"
        case .overcast: "阴天"
        case .fog: "轻雾"
        case .lightRain: "小雨"
        case .heavyRain: "大雨"
        case .thunderstorm: "雷暴"
        case .snow: "降雪"
        }
    }

    var symbol: String {
        switch self {
        case .clearDay: "sun.max.fill"
        case .clearNight: "moon.stars.fill"
        case .partlyCloudy: "cloud.sun.fill"
        case .overcast: "cloud.fill"
        case .fog: "cloud.fog.fill"
        case .lightRain: "cloud.drizzle.fill"
        case .heavyRain: "cloud.heavyrain.fill"
        case .thunderstorm: "cloud.bolt.rain.fill"
        case .snow: "cloud.snow.fill"
        }
    }

    static func fromWMO(_ code: Int, isDay: Bool) -> SkyWeatherKind {
        switch code {
        case 0: return isDay ? .clearDay : .clearNight
        case 1, 2: return .partlyCloudy
        case 3: return .overcast
        case 45, 48: return .fog
        case 51, 53, 55, 56, 57, 61, 80: return .lightRain
        case 63, 65, 66, 67, 81, 82: return .heavyRain
        case 71, 73, 75, 77, 85, 86: return .snow
        case 95, 96, 99: return .thunderstorm
        default: return isDay ? .partlyCloudy : .clearNight
        }
    }

    func skyColors(dark: Bool) -> [Color] {
        switch self {
        case .clearDay:
            return dark
                ? [Color(red: 0.16, green: 0.24, blue: 0.34), Color(red: 0.24, green: 0.22, blue: 0.18)]
                : [Color(red: 0.72, green: 0.85, blue: 0.96), Color(red: 0.97, green: 0.91, blue: 0.80)]
        case .clearNight:
            return [Color(red: 0.09, green: 0.13, blue: 0.24), Color(red: 0.15, green: 0.19, blue: 0.32)]
        case .partlyCloudy:
            return dark
                ? [Color(red: 0.16, green: 0.20, blue: 0.27), Color(red: 0.20, green: 0.22, blue: 0.25)]
                : [Color(red: 0.79, green: 0.86, blue: 0.93), Color(red: 0.91, green: 0.90, blue: 0.88)]
        case .overcast:
            return dark
                ? [Color(red: 0.15, green: 0.17, blue: 0.20), Color(red: 0.19, green: 0.20, blue: 0.22)]
                : [Color(red: 0.78, green: 0.81, blue: 0.84), Color(red: 0.86, green: 0.87, blue: 0.88)]
        case .fog:
            return dark
                ? [Color(red: 0.18, green: 0.19, blue: 0.21), Color(red: 0.23, green: 0.24, blue: 0.25)]
                : [Color(red: 0.85, green: 0.87, blue: 0.88), Color(red: 0.92, green: 0.91, blue: 0.89)]
        case .lightRain:
            return dark
                ? [Color(red: 0.11, green: 0.18, blue: 0.27), Color(red: 0.16, green: 0.23, blue: 0.31)]
                : [Color(red: 0.67, green: 0.79, blue: 0.89), Color(red: 0.80, green: 0.86, blue: 0.91)]
        case .heavyRain:
            return dark
                ? [Color(red: 0.08, green: 0.14, blue: 0.23), Color(red: 0.12, green: 0.18, blue: 0.27)]
                : [Color(red: 0.56, green: 0.70, blue: 0.84), Color(red: 0.72, green: 0.79, blue: 0.86)]
        case .thunderstorm:
            return [Color(red: 0.13, green: 0.15, blue: 0.26), Color(red: 0.24, green: 0.22, blue: 0.34)]
        case .snow:
            return dark
                ? [Color(red: 0.16, green: 0.21, blue: 0.28), Color(red: 0.22, green: 0.27, blue: 0.33)]
                : [Color(red: 0.83, green: 0.90, blue: 0.97), Color(red: 0.95, green: 0.97, blue: 0.99)]
        }
    }
}

struct WeatherDayForecast: Identifiable, Codable, Hashable, Sendable {
    let date: String
    let weatherCode: Int
    let minTempC: Double
    let maxTempC: Double
    var id: String { date }
    var kind: SkyWeatherKind { SkyWeatherKind.fromWMO(weatherCode, isDay: true) }
}

struct WeatherReport: Codable, Equatable, Sendable {
    let cityName: String
    let sourceLabel: String
    let modeKey: String?
    let latitude: Double
    let longitude: Double
    let temperatureC: Double
    let apparentC: Double
    let humidityPct: Int
    let windKmh: Double
    let weatherCode: Int
    let isDay: Bool
    let daily: [WeatherDayForecast]
    let updatedAt: Date

    var kind: SkyWeatherKind { SkyWeatherKind.fromWMO(weatherCode, isDay: isDay) }
}

private struct OpenMeteoResponse: Decodable {
    struct Current: Decodable {
        let temperature_2m: Double
        let apparent_temperature: Double
        let relative_humidity_2m: Int
        let wind_speed_10m: Double
        let weather_code: Int
        let is_day: Int
    }
    struct Daily: Decodable {
        let time: [String]
        let weather_code: [Int]
        let temperature_2m_max: [Double]
        let temperature_2m_min: [Double]
    }
    let current: Current
    let daily: Daily
}

/// Nonisolated delegate bridge required by Swift 6 strict concurrency (keeps NSObject.init() nonisolated).
private final class WeatherLocationBridge: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    var onAuthChange: (@Sendable (CLAuthorizationStatus) -> Void)?
    var onLocation: (@Sendable (Double, Double) -> Void)?
    var onFailure: (@Sendable (String) -> Void)?

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        onAuthChange?(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        onLocation?(loc.coordinate.latitude, loc.coordinate.longitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onFailure?(error.localizedDescription)
    }
}

/// Pure system-GPS + offline-city Open-Meteo weather engine. NEVER falls back to IP geolocation (VPN-safe).
@MainActor
final class WeatherService: ObservableObject {
    static let shared = WeatherService()

    @Published var report: WeatherReport?
    @Published var previewKind: SkyWeatherKind? = nil
    @Published var statusNote: String = ""
    @Published var loading = false
    @Published var selectedCity: WeatherCity?

    private let manager = CLLocationManager()
    private let bridge = WeatherLocationBridge()
    private var authContinuation: CheckedContinuation<CLAuthorizationStatus, Never>?
    private var locationContinuation: CheckedContinuation<(Double, Double), Error>?
    private var activeAuthGen: UInt64?
    private var activeLocationGen: UInt64?
    private var authTimeoutTask: Task<Void, Never>?
    private var locationTimeoutTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    private var refreshGen: UInt64 = 0
    private let cacheKey = "lifeos.weather.report.v1"
    private let cityKey = "lifeos.weather.city.v1"
    private let cacheTTL: TimeInterval = 30 * 60

    private init() {
        bridge.onAuthChange = { [weak self] status in
            Task { @MainActor in
                guard let self, status != .notDetermined,
                      let gen = self.activeAuthGen, gen == self.refreshGen,
                      let pending = self.authContinuation else { return }
                self.activeAuthGen = nil
                self.authTimeoutTask?.cancel()
                self.authTimeoutTask = nil
                self.authContinuation = nil
                pending.resume(returning: status)
            }
        }
        bridge.onLocation = { [weak self] lat, lon in
            Task { @MainActor in
                guard let self,
                      let gen = self.activeLocationGen, gen == self.refreshGen,
                      let pending = self.locationContinuation else { return }
                self.activeLocationGen = nil
                self.locationTimeoutTask?.cancel()
                self.locationTimeoutTask = nil
                self.locationContinuation = nil
                pending.resume(returning: (lat, lon))
            }
        }
        bridge.onFailure = { [weak self] message in
            Task { @MainActor in
                guard let self,
                      let gen = self.activeLocationGen, gen == self.refreshGen,
                      let pending = self.locationContinuation else { return }
                self.activeLocationGen = nil
                self.locationTimeoutTask?.cancel()
                self.locationTimeoutTask = nil
                self.locationContinuation = nil
                pending.resume(throwing: NSError(
                    domain: "LifeOSWeather", code: 3, userInfo: [NSLocalizedDescriptionKey: message]
                ))
            }
        }
        manager.delegate = bridge
        manager.desiredAccuracy = kCLLocationAccuracyKilometer

        if let data = UserDefaults.standard.data(forKey: cityKey),
           let saved = try? JSONDecoder().decode(WeatherCity.self, from: data) {
            selectedCity = saved
        }
        let expectedModeKey = selectedCity.map { "city:\($0.id)" } ?? "gps"
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           let cached = try? JSONDecoder().decode(WeatherReport.self, from: data) {
            if cached.modeKey == expectedModeKey {
                report = cached
            } else {
                UserDefaults.standard.removeObject(forKey: cacheKey)
            }
        }
    }

    var isWeatherNetworkEnabled: Bool {
        UserDefaults.standard.object(forKey: "calendarWeatherEnabled") as? Bool ?? true
    }

    private var currentModeKey: String {
        selectedCity.map { "city:\($0.id)" } ?? "gps"
    }

    /// Returns nil when no preview and no real report exists (lets PoolCalendar fall back to calm neutral ink-blue).
    var effectiveKind: SkyWeatherKind? {
        if let preview = previewKind { return preview }
        guard isWeatherNetworkEnabled else { return nil }
        return report?.kind
    }

    func handleNetworkToggle(enabled: Bool) {
        if !enabled {
            refreshGen &+= 1
            refreshTask?.cancel()
            refreshTask = nil
            cancelPendingLocationWaits()
            loading = false
            statusNote = "日历天气已在设置中暂停联网"
        } else {
            Task { await refreshIfNeeded() }
        }
    }

    func chooseManualCity(_ city: WeatherCity) async {
        selectedCity = city
        if let data = try? JSONEncoder().encode(city) {
            UserDefaults.standard.set(data, forKey: cityKey)
        }
        if report?.modeKey != "city:\(city.id)" {
            report = nil
            UserDefaults.standard.removeObject(forKey: cacheKey)
        }
        await refresh(force: true)
    }

    func useSystemGPS() async {
        selectedCity = nil
        UserDefaults.standard.removeObject(forKey: cityKey)
        if report?.modeKey != "gps" {
            report = nil
            UserDefaults.standard.removeObject(forKey: cacheKey)
        }
        await refresh(force: true)
    }

    func refreshIfNeeded() async {
        guard isWeatherNetworkEnabled else { return }
        if let existing = report,
           existing.modeKey == currentModeKey,
           Date().timeIntervalSince(existing.updatedAt) < cacheTTL {
            return
        }
        await refresh(force: false)
    }

    private func cancelPendingLocationWaits() {
        manager.stopUpdatingLocation()
        activeAuthGen = nil
        activeLocationGen = nil
        authTimeoutTask?.cancel()
        authTimeoutTask = nil
        if let pending = authContinuation {
            authContinuation = nil
            pending.resume(returning: manager.authorizationStatus)
        }
        locationTimeoutTask?.cancel()
        locationTimeoutTask = nil
        if let pending = locationContinuation {
            locationContinuation = nil
            pending.resume(throwing: CancellationError())
        }
    }

    func refresh(force: Bool) async {
        if !force && loading { return }
        if force {
            refreshTask?.cancel()
            cancelPendingLocationWaits()
        }
        guard isWeatherNetworkEnabled else {
            loading = false
            statusNote = "日历天气已在设置中暂停联网"
            return
        }

        refreshGen &+= 1
        let gen = refreshGen
        loading = true
        statusNote = ""

        let chosenCity = selectedCity
        let modeKey = currentModeKey
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.refreshGen == gen {
                    self.loading = false
                }
            }
            do {
                let coord: (lat: Double, lon: Double, label: String, source: String)
                if let city = chosenCity {
                    coord = (city.latitude, city.longitude, city.name, "手动选城")
                } else {
                    let (lat, lon) = try await self.requestSystemLocation(gen: gen)
                    try Task.checkCancellation()
                    let nearest = CityCatalog.nearest(latitude: lat, longitude: lon)
                    coord = (lat, lon, nearest?.name ?? "当前位置", "系统定位")
                }
                try Task.checkCancellation()
                let fetched = try await self.fetchOpenMeteo(
                    lat: coord.lat, lon: coord.lon, cityName: coord.label, source: coord.source, modeKey: modeKey
                )
                try Task.checkCancellation()
                guard self.refreshGen == gen, self.isWeatherNetworkEnabled else { return }
                self.report = fetched
                self.statusNote = "已更新"
                if let data = try? JSONEncoder().encode(fetched) {
                    UserDefaults.standard.set(data, forKey: self.cacheKey)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.refreshGen == gen else { return }
                self.statusNote = self.report != nil
                    ? "刷新失败（\(error.localizedDescription)），已保留上次缓存"
                    : error.localizedDescription
            }
        }
        refreshTask = task
        await task.value
    }

    private func requestSystemLocation(gen: UInt64) async throws -> (Double, Double) {
        var status = manager.authorizationStatus
        if status == .notDetermined {
            status = await withCheckedContinuation { continuation in
                authTimeoutTask?.cancel()
                if let prev = authContinuation {
                    prev.resume(returning: manager.authorizationStatus)
                }
                activeAuthGen = gen
                authContinuation = continuation
                authTimeoutTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    guard !Task.isCancelled, let self, self.refreshGen == gen, let pending = self.authContinuation else { return }
                    self.activeAuthGen = nil
                    self.authContinuation = nil
                    pending.resume(returning: self.manager.authorizationStatus)
                }
                manager.requestWhenInUseAuthorization()
            }
        }
        try Task.checkCancellation()
        guard self.refreshGen == gen else { throw CancellationError() }
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            throw NSError(domain: "LifeOSWeather", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "未开启系统定位权限，请点上方天气胶囊手动选城（绝不用 IP 猜测）。"
            ])
        }
        return try await withCheckedThrowingContinuation { continuation in
            locationTimeoutTask?.cancel()
            if let prev = locationContinuation {
                prev.resume(throwing: CancellationError())
            }
            activeLocationGen = gen
            locationContinuation = continuation
            locationTimeoutTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard !Task.isCancelled, let self, self.refreshGen == gen, let pending = self.locationContinuation else { return }
                self.manager.stopUpdatingLocation()
                self.activeLocationGen = nil
                self.locationContinuation = nil
                pending.resume(throwing: NSError(domain: "LifeOSWeather", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "系统定位超时，可在天气胶囊里直接搜索并选择城市。"
                ]))
            }
            manager.requestLocation()
        }
    }

    private func fetchOpenMeteo(lat: Double, lon: Double, cityName: String, source: String, modeKey: String) async throws -> WeatherReport {
        // Round coordinates to ~1.1 km precision before external lookup AND before persisting local cache.
        let roundedLat = (lat * 100).rounded() / 100
        let roundedLon = (lon * 100).rounded() / 100
        guard var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast") else {
            throw URLError(.badURL)
        }
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.2f", roundedLat)),
            URLQueryItem(name: "longitude", value: String(format: "%.2f", roundedLon)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,wind_speed_10m,weather_code,is_day"),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "forecast_days", value: "7"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        guard let url = comps.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let decoded = try JSONDecoder().decode(OpenMeteoResponse.self, from: data)
        let count = min(decoded.daily.time.count, decoded.daily.weather_code.count,
                        decoded.daily.temperature_2m_min.count, decoded.daily.temperature_2m_max.count)
        let days = (0..<count).map { idx in
            WeatherDayForecast(
                date: decoded.daily.time[idx],
                weatherCode: decoded.daily.weather_code[idx],
                minTempC: decoded.daily.temperature_2m_min[idx],
                maxTempC: decoded.daily.temperature_2m_max[idx]
            )
        }
        return WeatherReport(
            cityName: cityName,
            sourceLabel: source,
            modeKey: modeKey,
            latitude: roundedLat,
            longitude: roundedLon,
            temperatureC: decoded.current.temperature_2m,
            apparentC: decoded.current.apparent_temperature,
            humidityPct: decoded.current.relative_humidity_2m,
            windKmh: decoded.current.wind_speed_10m,
            weatherCode: decoded.current.weather_code,
            isDay: decoded.current.is_day == 1,
            daily: days,
            updatedAt: Date()
        )
    }
}
