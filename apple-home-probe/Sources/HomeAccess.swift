import HomeKit

@MainActor
final class HomeAccess: NSObject, @preconcurrency HMHomeManagerDelegate {
    enum State {
        case waitingForPermission
        case waitingForHomes
        case denied
        case ready([HMHome])
    }

    private let receive: (State) -> Void
    private var manager: HMHomeManager?
    private var receivedHomes = false

    init(receive: @escaping (State) -> Void) {
        self.receive = receive
    }

    func inspect() {
        if let manager {
            publish(manager)
            return
        }
        let manager = HMHomeManager()
        self.manager = manager
        manager.delegate = self
        publish(manager)
    }

    func homeManagerDidUpdateHomes(_ manager: HMHomeManager) {
        receivedHomes = true
        publish(manager)
    }

    func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) {
        publish(manager, status: status)
    }

    private func publish(_ manager: HMHomeManager, status: HMHomeManagerAuthorizationStatus? = nil) {
        let status = status ?? manager.authorizationStatus
        if status.contains(.authorized) {
            receive(receivedHomes ? .ready(manager.homes) : .waitingForHomes)
        } else {
            receive(status.contains(.restricted) || status.contains(.determined) ? .denied : .waitingForPermission)
        }
    }
}
