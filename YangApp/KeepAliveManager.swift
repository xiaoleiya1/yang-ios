import AVFoundation
import CoreLocation
import Foundation

/// Keep-alive without a paid developer account: significant-location
/// updates and an optional silent audio session keep the app resident
/// in the background so it can poll the push queue and post local
/// notifications. Both are user toggles in local settings.
final class KeepAliveManager: NSObject, CLLocationManagerDelegate {
    static let shared = KeepAliveManager()
    private let locationManager = CLLocationManager()
    private var audioPlayer: AVAudioPlayer?
    private var pollTimer: Timer?

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.distanceFilter = 50
        // A phone call / Siri / another app's audio interrupts the
        // silent loop; without resuming, keep-alive silently dies
        // and background notifications go back to ~30s+ lag.
        NotificationCenter.default.addObserver(
            self, selector: #selector(audioInterrupted(_:)),
            name: AVAudioSession.interruptionNotification, object: nil)
    }

    func apply() {
        // Bark mode: keep-alive fully off (no silent audio, no
        // location, no 5s polling) — Bark pushes instead.
        if PushManager.barkMode {
            pollTimer?.invalidate()
            pollTimer = nil
            audioPlayer?.stop()
            audioPlayer = nil
            try? AVAudioSession.sharedInstance().setActive(
                false, options: .notifyOthersOnDeactivation)
            locationManager.stopMonitoringSignificantLocationChanges()
            locationManager.stopUpdatingLocation()
            locationManager.allowsBackgroundLocationUpdates = false
            LiveActivityManager.shared.apply()
            return
        }
        let defaults = UserDefaults.standard
        // Silent-audio keep-alive on by default: without it iOS
        // suspends the app and notifications lag ~30s+.
        defaults.register(defaults: ["yang-keepalive-audio": true])
        let locationDenied =
            locationManager.authorizationStatus == .denied
            || locationManager.authorizationStatus == .restricted
        if defaults.bool(forKey: "yang-keepalive-location"),
           !locationDenied {
            locationManager.allowsBackgroundLocationUpdates = true
            if locationManager.authorizationStatus == .notDetermined
                || locationManager.authorizationStatus
                    == .authorizedWhenInUse {
                locationManager.requestAlwaysAuthorization()
            }
            locationManager.startMonitoringSignificantLocationChanges()
            locationManager.startUpdatingLocation()
        } else {
            locationManager.stopMonitoringSignificantLocationChanges()
            locationManager.stopUpdatingLocation()
            locationManager.allowsBackgroundLocationUpdates = false
        }
        if defaults.bool(forKey: "yang-keepalive-audio") {
            startSilentAudio()
        } else if audioPlayer != nil {
            audioPlayer?.stop()
            audioPlayer = nil
            // Release the session too, otherwise it stays active
            // (and keeps ducking/mixing) after the toggle is off.
            try? AVAudioSession.sharedInstance().setActive(
                false, options: .notifyOthersOnDeactivation)
        }
        startPolling()
        // Reconcile the island with the notification switch.
        LiveActivityManager.shared.apply()
    }

    private func startSilentAudio() {
        // apply() runs on every settings toggle; don't restart the
        // loop (and re-activate the session) if it's already playing.
        guard audioPlayer?.isPlaying != true else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(
                .playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            // One second of silence, looped.
            let sampleRate = 8000
            var data = Data()
            let header = wavHeader(sampleRate: sampleRate, samples: sampleRate)
            data.append(header)
            data.append(Data(count: sampleRate * 2))
            audioPlayer = try AVAudioPlayer(data: data)
            audioPlayer?.numberOfLoops = -1
            audioPlayer?.volume = 0
            audioPlayer?.play()
        } catch {
            // Audio keep-alive is best-effort.
        }
    }

    private func wavHeader(sampleRate: Int, samples: Int) -> Data {
        var header = Data()
        func append(_ string: String) { header.append(Data(string.utf8)) }
        func append32(_ value: UInt32) {
            var v = value.littleEndian
            header.append(Data(bytes: &v, count: 4))
        }
        func append16(_ value: UInt16) {
            var v = value.littleEndian
            header.append(Data(bytes: &v, count: 2))
        }
        let dataSize = UInt32(samples * 2)
        append("RIFF"); append32(36 + dataSize); append("WAVE")
        append("fmt "); append32(16); append16(1); append16(1)
        append32(UInt32(sampleRate)); append32(UInt32(sampleRate * 2))
        append16(2); append16(16)
        append("data"); append32(dataSize)
        return header
    }

    @objc private func audioInterrupted(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .ended,
              UserDefaults.standard.bool(forKey: "yang-keepalive-audio")
        else { return }
        audioPlayer?.stop()
        audioPlayer = nil
        startSilentAudio()
        PushManager.shared.fetchPending { _ in }
    }

    private func startPolling() {
        // apply() runs on every become-active and settings
        // toggle; recreating the timer each time kept pushing
        // the next poll out and fired an extra fetch.
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 5, repeats: true) { _ in
            PushManager.shared.fetchPending { _ in }
        }
        timer.tolerance = 1
        // .common so polling isn't paused while the user scrolls.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        PushManager.shared.fetchPending { _ in }
    }

    func locationManager(_ manager: CLLocationManager,
                         didUpdateLocations locations: [CLLocation]) {
        PushManager.shared.fetchPending { _ in }
    }
}
