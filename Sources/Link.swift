import CoreBluetooth
import Foundation

/// Holds a standing connection to PocketOS and asks iOS for ANCS access. It reads and writes no data.
/// A Bluetooth bond identifies the device; it never authorizes commands.
final class Link: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let name = "PocketOS-T5S3"
    static let service = CBUUID(string: "504B4554-4F53-424C-4531-000000000001")
    private static let key = "peripheral"

    private(set) var conn = Conn.unpaired { didSet { onChange?() } }
    private(set) var ancsAllowed = false { didSet { onChange?() } }
    private(set) var rssi: Int? { didSet { if rssi != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "pocketlink"])
    }

    private var savedID: UUID? {
        UserDefaults.standard.string(forKey: Self.key).flatMap(UUID.init(uuidString:))
    }

    func forget() {
        UserDefaults.standard.removeObject(forKey: Self.key)
        central.stopScan()
        let old = peripheral
        peripheral = nil
        if let old { central.cancelPeripheralConnection(old) }
        ancsAllowed = false
        conn = .unpaired
    }

    func readSignal() { if let p = peripheral, p.state == .connected { p.readRSSI() } }
    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        // 127 means the reading is unavailable.
        if error == nil, RSSI.intValue != 127 { rssi = RSSI.intValue }
    }

    /// Scans only when the user asks to pair.
    func pair() {
        guard central.state == .poweredOn else { return }
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.service]).first { return connect(p) }
        conn = .connecting
        central.scanForPeripherals(withServices: nil)
    }

    private func resume() {
        if let p = peripheral { return connect(p) }
        if let id = savedID, let p = central.retrievePeripherals(withIdentifiers: [id]).first { return connect(p) }
        conn = .unpaired
    }

    // A pending connect never times out, so iOS completes it whenever the device is in range.
    private func connect(_ p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        p.delegate = self
        ancsAllowed = p.ancsAuthorized
        conn = p.state == .connected ? .unauth : (savedID == nil ? .connecting : .disconnected)
        central.connect(p, options: [CBConnectPeripheralOptionRequiresANCS: true])
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        peripheral = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { resume() } else { conn = savedID == nil ? .unpaired : .disconnected }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        let advertised = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        if (advertised ?? p.name) == Self.name { connect(p) }
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.key)
        ancsAllowed = p.ancsAuthorized
        conn = .unauth
    }

    func centralManager(_ central: CBCentralManager, didUpdateANCSAuthorizationFor p: CBPeripheral) {
        ancsAllowed = p.ancsAuthorized
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p == peripheral else { return }
        rssi = nil
        connect(p)
        conn = .reconnecting
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        conn = .disconnected
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if let self, self.peripheral == p { self.connect(p) }
        }
    }
}
