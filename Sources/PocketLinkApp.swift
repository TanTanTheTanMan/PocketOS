import CoreBluetooth
import SwiftUI

// Holds a standing connection to PocketOS. It reads and writes no data.
final class Link: NSObject, ObservableObject, CBCentralManagerDelegate {
    static let name = "PocketOS-T5S3"
    static let service = CBUUID(string: "504B4554-4F53-424C-4531-000000000001")
    private static let key = "peripheral"

    @Published var status = "Starting"
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "pocketlink"])
    }

    func forget() {
        UserDefaults.standard.removeObject(forKey: Self.key)
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        start()
    }

    private func start() {
        guard central.state == .poweredOn else { return }
        if let p = peripheral { return connect(p) }
        if let saved = UserDefaults.standard.string(forKey: Self.key), let id = UUID(uuidString: saved),
           let p = central.retrievePeripherals(withIdentifiers: [id]).first {
            return connect(p)
        }
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.service]).first {
            return connect(p)
        }
        // First setup only, app in the foreground: the device advertises its name, not the service.
        status = "Searching for \(Self.name)"
        central.scanForPeripherals(withServices: nil)
    }

    // A pending connect never times out, so iOS completes it whenever the device is in range.
    private func connect(_ p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        status = p.state == .connected ? "Connected" : "Waiting for device"
        central.connect(p)
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        peripheral = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { start() } else { status = "Bluetooth unavailable" }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        if (advertised ?? p.name) == Self.name { connect(p) }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.key)
        status = "Connected"
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if p == peripheral { connect(p) }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        status = "Connection failed"
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.peripheral == p { self?.connect(p) }
        }
    }
}

@main
struct PocketLinkApp: App {
    @StateObject private var link = Link()

    var body: some Scene {
        WindowGroup {
            VStack(spacing: 24) {
                Text("PocketLink").font(.largeTitle.bold())
                Text(link.status)
                Button("Forget device") { link.forget() }
            }
            .padding()
        }
    }
}
