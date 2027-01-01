import SwiftUI
import MapKit
import CoreLocation
import UIKit

struct ContentView: View {
    @StateObject private var manager = LocationManager()
    @State private var selectedCoordinate: CLLocationCoordinate2D?
    @State private var centerCoordinate: CLLocationCoordinate2D?
    @State private var centerToken = 0
    @State private var copied = false

    var body: some View {
        VStack(spacing: 14) {
            Text("点地图选位置")
                .font(.headline)

            MapView(
                selectedCoordinate: selectedCoordinate,
                centerCoordinate: centerCoordinate,
                centerToken: centerToken
            ) { coordinate in
                selectedCoordinate = coordinate
                copied = false
            }
            .frame(maxHeight: .infinity)
            .cornerRadius(18)

            if let coordinate = selectedCoordinate {
                Text(String(format: "已选：%.5f, %.5f", coordinate.latitude, coordinate.longitude))
                    .font(.subheadline)
            } else {
                Text("还没选位置")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            HStack(spacing: 12) {
                Button("应用到此 App") {
                    if let coordinate = selectedCoordinate {
                        manager.setFakeLocation(coordinate)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedCoordinate == nil)

                Button("恢复真实定位") {
                    manager.restoreLocation()
                }
                .buttonStyle(.bordered)
            }

            HStack(spacing: 12) {
                Button("回到我的位置") {
                    if let coordinate = manager.realCoordinate {
                        centerCoordinate = coordinate
                        centerToken += 1
                    }
                }
                .buttonStyle(.bordered)
                .disabled(manager.realCoordinate == nil)

                Button(copied ? "已复制" : "复制坐标") {
                    if let coordinate = selectedCoordinate {
                        UIPasteboard.general.string = String(
                            format: "%.6f, %.6f",
                            coordinate.latitude, coordinate.longitude
                        )
                        copied = true
                    }
                }
                .buttonStyle(.bordered)
                .disabled(selectedCoordinate == nil)
            }

            Text(manager.statusText)
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Text("只改本 App 的位置，不能改整个手机。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding()
    }
}

// MARK: - 地图（可点选）

final class SelectedAnnotation: NSObject, MKAnnotation {
    var coordinate: CLLocationCoordinate2D
    var title: String?
    init(coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
        self.title = "已选位置"
    }
}

struct MapView: UIViewRepresentable {
    var selectedCoordinate: CLLocationCoordinate2D?
    var centerCoordinate: CLLocationCoordinate2D?
    var centerToken: Int
    var onSelect: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSelect: onSelect)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = true
        mapView.userTrackingMode = .none
        let beijing = CLLocationCoordinate2D(latitude: 39.9042, longitude: 116.4074)
        mapView.region = MKCoordinateRegion(
            center: beijing,
            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        )
        let tap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        mapView.addGestureRecognizer(tap)
        context.coordinator.mapView = mapView
        return mapView
    }

    func updateUIView(_ mapView: MKMapView, context: Context) {
        context.coordinator.onSelect = onSelect

        let old = mapView.annotations.compactMap { $0 as? SelectedAnnotation }
        if let coordinate = selectedCoordinate {
            if let existing = old.first,
               abs(existing.coordinate.latitude - coordinate.latitude) < 0.0000001,
               abs(existing.coordinate.longitude - coordinate.longitude) < 0.0000001 {
                // 已是这个点，不重复加
            } else {
                mapView.removeAnnotations(old)
                mapView.addAnnotation(SelectedAnnotation(coordinate: coordinate))
            }
        } else if !old.isEmpty {
            mapView.removeAnnotations(old)
        }

        if centerToken != context.coordinator.lastCenterToken,
           let coordinate = centerCoordinate {
            context.coordinator.lastCenterToken = centerToken
            let region = MKCoordinateRegion(
                center: coordinate,
                span: MKCoordinateSpan(latitudeDelta: 0.02, longitudeDelta: 0.02)
            )
            mapView.setRegion(region, animated: true)
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var onSelect: (CLLocationCoordinate2D) -> Void
        weak var mapView: MKMapView?
        var lastCenterToken = 0

        init(onSelect: @escaping (CLLocationCoordinate2D) -> Void) {
            self.onSelect = onSelect
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let mapView = mapView else { return }
            let point = gesture.location(in: mapView)
            let coordinate = mapView.convert(point, toCoordinateFrom: mapView)
            onSelect(coordinate)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if annotation is MKUserLocation { return nil }
            let id = "selected"
            var view = mapView.dequeueReusableAnnotationView(withIdentifier: id) as? MKMarkerAnnotationView
            if view == nil {
                view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: id)
                view?.canShowCallout = true
            } else {
                view?.annotation = annotation
            }
            view?.markerTintColor = .systemRed
            return view
        }
    }
}

// MARK: - 定位

final class LocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var fakeLocation: CLLocation?

    @Published var statusText = "尚未设置模拟位置"
    @Published var realCoordinate: CLLocationCoordinate2D?

    // 本 App 实际使用的位置：设了模拟就用模拟，否则用真实
    var currentLocation: CLLocation? {
        if let fakeLocation = fakeLocation { return fakeLocation }
        return manager.location
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func setFakeLocation(_ coordinate: CLLocationCoordinate2D) {
        fakeLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        statusText = String(
            format: "本 App 使用：%.5f, %.5f",
            coordinate.latitude, coordinate.longitude
        )
    }

    func restoreLocation() {
        fakeLocation = nil
        statusText = "已恢复真实定位"
        manager.startUpdatingLocation()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        if let location = locations.last {
            realCoordinate = location.coordinate
        }
        if fakeLocation == nil, let location = locations.last {
            statusText = String(
                format: "真实位置：%.5f, %.5f",
                location.coordinate.latitude, location.coordinate.longitude
            )
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        statusText = "定位失败：\(error.localizedDescription)"
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse
            || manager.authorizationStatus == .authorizedAlways {
            manager.startUpdatingLocation()
        }
    }
}
