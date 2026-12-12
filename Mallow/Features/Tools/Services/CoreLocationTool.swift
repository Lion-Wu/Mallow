//
//  CoreLocationTool.swift
//  Mallow
//
//  Created by Codex on 2026.06.22.
//

import Foundation
#if canImport(CoreLocation)
import CoreLocation
#endif
#if canImport(Contacts)
import Contacts
#endif

protocol LocationToolServing: Sendable {
    func currentLocation(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload
}

struct CoreLocationTool: LocationToolServing {
    func currentLocation(arguments: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        #if canImport(CoreLocation)
        try Task.checkCancellation()
        let provider = await LocationSnapshotProvider()
        let location = try await provider.currentLocation()
        let place = try await provider.reverseGeocodedPlace(for: location)
        try Task.checkCancellation()

        var payload: [String: JSONValue] = [
            "latitude": .number((location.coordinate.latitude * 100_000).rounded() / 100_000),
            "longitude": .number((location.coordinate.longitude * 100_000).rounded() / 100_000),
            "horizontal_accuracy_meters": .number(location.horizontalAccuracy),
            "timestamp": .string(ChatToolTimeFormatter.localISO8601String(from: location.timestamp)),
            "timestamp_utc": .string(ChatToolTimeFormatter.utcISO8601String(from: location.timestamp)),
            "place": place?.jsonValue ?? .null
        ]
        payload.merge(ChatToolTimeFormatter.timeZonePayloadFields(for: location.timestamp)) { current, _ in current }

        let summary = place?.displayName.map {
            String(format: NSLocalizedString("TOOLS_LOCATION_READ_DETAIL", value: "Current location was read: %@.", comment: "Tool summary"), $0)
        } ?? NSLocalizedString("TOOLS_LOCATION_READ", value: "Current location was read.", comment: "Tool summary")
        return ChatToolExecutionPayload(payload: payload, summary: summary)
        #else
        throw ChatToolError.unsupported(NSLocalizedString("TOOLS_LOCATION_UNSUPPORTED", value: "Location access is not available on this platform.", comment: "Tool-use error"))
        #endif
    }
}

#if canImport(CoreLocation)
struct LocationPlaceDescription: Sendable {
    let formattedAddress: String?
    let name: String?
    let country: String?
    let countryCode: String?
    let administrativeArea: String?
    let subAdministrativeArea: String?
    let locality: String?
    let subLocality: String?
    let postalCode: String?
    let thoroughfare: String?
    let subThoroughfare: String?
    let areasOfInterest: [String]
    let inlandWater: String?
    let ocean: String?

    init(placemark: CLPlacemark) {
        #if canImport(Contacts)
        formattedAddress = placemark.postalAddress.map { postalAddress in
            CNPostalAddressFormatter.string(from: postalAddress, style: .mailingAddress)
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        }
        #else
        formattedAddress = nil
        #endif
        name = placemark.name
        country = placemark.country
        countryCode = placemark.isoCountryCode
        administrativeArea = placemark.administrativeArea
        subAdministrativeArea = placemark.subAdministrativeArea
        locality = placemark.locality
        subLocality = placemark.subLocality
        postalCode = placemark.postalCode
        thoroughfare = placemark.thoroughfare
        subThoroughfare = placemark.subThoroughfare
        areasOfInterest = placemark.areasOfInterest ?? []
        inlandWater = placemark.inlandWater
        ocean = placemark.ocean
    }

    var jsonValue: JSONValue {
        let stringFields: [(String, String?)] = [
            ("formatted_address", formattedAddress),
            ("name", name),
            ("country", country),
            ("country_code", countryCode),
            ("administrative_area", administrativeArea),
            ("sub_administrative_area", subAdministrativeArea),
            ("locality", locality),
            ("sub_locality", subLocality),
            ("postal_code", postalCode),
            ("thoroughfare", thoroughfare),
            ("sub_thoroughfare", subThoroughfare),
            ("inland_water", inlandWater),
            ("ocean", ocean)
        ]
        var fields: [String: JSONValue] = [:]
        for (key, value) in stringFields {
            if let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                fields[key] = .string(trimmed)
            }
        }
        if !areasOfInterest.isEmpty {
            fields["areas_of_interest"] = .array(areasOfInterest.map(JSONValue.string))
        }
        return .object(fields)
    }

    var displayName: String? {
        formattedAddress ?? name ?? [subLocality, locality, subAdministrativeArea, administrativeArea, country]
            .lazy
            .compactMap { value in
                let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed?.isEmpty == false ? trimmed : nil
            }
            .first
    }
}

@MainActor
private final class LocationSnapshotProvider: NSObject, @preconcurrency CLLocationManagerDelegate, @unchecked Sendable {
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var continuation: CheckedContinuation<CLLocation, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var didStartUpdating = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func currentLocation() async throws -> CLLocation {
        try Task.checkCancellation()
        guard CLLocationManager.locationServicesEnabled() else {
            throw ChatToolError.unsupported(NSLocalizedString("TOOLS_LOCATION_SERVICES_DISABLED", value: "Location services are disabled.", comment: "Tool-use error"))
        }

        let location = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                self.timeoutTask = Task { @MainActor [weak self] in
                    do {
                        try await Task.sleep(nanoseconds: 15_000_000_000)
                    } catch {
                        return
                    }
                    self?.finish(.failure(ChatToolError.failed(NSLocalizedString("TOOLS_LOCATION_TIMEOUT", value: "Location request timed out.", comment: "Tool-use error"))))
                }
                handleAuthorizationStatus(manager.authorizationStatus)
            }
        } onCancel: {
            Task { @MainActor in
                self.finish(.failure(CancellationError()))
            }
        }
        try Task.checkCancellation()
        return location
    }

    func reverseGeocodedPlace(for location: CLLocation) async throws -> LocationPlaceDescription? {
        try Task.checkCancellation()
        let placemarks = await withTaskCancellationHandler {
            try? await geocoder.reverseGeocodeLocation(location)
        } onCancel: {
            Task { @MainActor in
                self.geocoder.cancelGeocode()
            }
        }
        try Task.checkCancellation()
        return placemarks?.first.map(LocationPlaceDescription.init(placemark:))
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        handleAuthorizationStatus(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        finish(.success(location))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let locationError = error as? CLError, locationError.code == .locationUnknown, didStartUpdating {
            return
        }
        finish(.failure(ChatToolError.failed(error.localizedDescription)))
    }

    private func handleAuthorizationStatus(_ status: CLAuthorizationStatus) {
        guard continuation != nil else { return }
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if Self.isAuthorized(status) {
            requestSnapshot()
        } else {
            finish(.failure(ChatToolError.denied(NSLocalizedString("TOOLS_LOCATION_PERMISSION_DENIED", value: "Location permission was denied.", comment: "Tool-use error"))))
        }
    }

    private func requestSnapshot() {
        guard continuation != nil else { return }
        if let cached = manager.location,
           cached.horizontalAccuracy >= 0,
           abs(cached.timestamp.timeIntervalSinceNow) < 120 {
            finish(.success(cached))
            return
        }
        manager.requestLocation()
        if !didStartUpdating {
            didStartUpdating = true
            manager.startUpdatingLocation()
        }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        manager.stopUpdatingLocation()
        didStartUpdating = false
        continuation.resume(with: result)
    }

    private static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        #if os(visionOS)
        status == .authorizedWhenInUse
        #elseif os(macOS)
        status == .authorizedAlways || status == .authorized
        #else
        status == .authorizedAlways || status == .authorizedWhenInUse
        #endif
    }
}
#endif

import MapKit

enum MapsTool {
    private static func coordinate(_ args: ChatToolArgumentReader, _ key: String) throws -> CLLocation {
        guard case let .object(fields)? = args.value(key),
              case let .number(latitude)? = fields["latitude"],
              case let .number(longitude)? = fields["longitude"] else { throw invalid }
        return CLLocation(latitude: latitude, longitude: longitude)
    }

    private static var invalid: ChatToolError {
        .invalidArguments(String(localized: "TOOLS_ARGUMENTS_INVALID_JSON", defaultValue: "Tool arguments were not valid JSON."))
    }

    static func search(_ args: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = try args.requiredString("query")
        let center = args.contains("center") ? try coordinate(args, "center") : nil
        if let center {
            let width = 2 * (args.number("radius_m") ?? 5000)
            request.region = MKCoordinateRegion(center: center.coordinate, latitudinalMeters: width, longitudinalMeters: width)
        } else if args.contains("radius_m") { throw invalid }
        let limit = try args.int("limit", default: 5, range: 1...20)
        let response = try await MKLocalSearch(request: request).start()
        try Task.checkCancellation()
        let matches = response.mapItems.prefix(limit).map { item -> JSONValue in
            let location: CLLocation
            let address: String?
            if #available(iOS 26, macOS 26, visionOS 26, *) {
                location = item.location
                address = item.address?.fullAddress
            } else {
                let point = item.placemark.coordinate
                location = CLLocation(latitude: point.latitude, longitude: point.longitude)
                address = item.placemark.title
            }
            var fields: [String: JSONValue] = [
                "name": .string(item.name ?? ""), "address": .string(address ?? ""),
                "latitude": .number(location.coordinate.latitude), "longitude": .number(location.coordinate.longitude)
            ]
            if let center { fields["distance_m"] = .number(location.distance(from: center)) }
            if let url = item.url { fields["website"] = .string(url.absoluteString) }
            return .object(fields)
        }
        return ChatToolExecutionPayload(payload: ["places": .array(matches), "truncated": .bool(response.mapItems.count > limit)],
                                        summary: String(localized: "TOOLS_PLACES", defaultValue: "Search Places"))
    }

    static func route(_ args: ChatToolArgumentReader) async throws -> ChatToolExecutionPayload {
        let origin = try coordinate(args, "from")
        let destination = try coordinate(args, "to")
        let mode = try args.requiredString("mode")
        var fields: [String: JSONValue] = ["straight_m": .number(origin.distance(from: destination)), "mode": .string(mode)]
        if mode != "straight" {
            func point(_ location: CLLocation) -> MKMapItem {
                if #available(iOS 26, macOS 26, visionOS 26, *) {
                    return MKMapItem(location: location, address: nil)
                }
                return MKMapItem(placemark: MKPlacemark(coordinate: location.coordinate))
            }
            let request = MKDirections.Request()
            request.source = point(origin)
            request.destination = point(destination)
            request.transportType = mode == "walking" ? .walking : .automobile
            let response = try await MKDirections(request: request).calculate()
            try Task.checkCancellation()
            guard let route = response.routes.first else { throw ChatToolError.failed(String(localized: "COMMON_UNAVAILABLE", defaultValue: "Not Available")) }
            fields["distance_m"] = .number(route.distance)
            fields["expected_seconds"] = .number(route.expectedTravelTime)
            let from = origin.coordinate
            let to = destination.coordinate
            fields["maps_url"] = .string("https://maps.apple.com/?saddr=\(from.latitude),\(from.longitude)&daddr=\(to.latitude),\(to.longitude)&dirflg=\(mode == "walking" ? "w" : "d")")
        }
        return ChatToolExecutionPayload(payload: fields, summary: String(localized: "TOOLS_ROUTE", defaultValue: "Route"))
    }
}
