/// Paths of the speaker settings tree used by this client.
enum APIPath {
    static let volume = "player:volume"
    static let mute = "settings:/mediaPlayer/mute"
    /// Input, and power: `standby` / `powerOn` are written here too.
    static let physicalSource = "settings:/kef/play/physicalSource"
    static let deviceName = "settings:/deviceName"
    static let macAddress = "settings:/system/primaryMacAddress"
    static let modelCode = "settings:/kef/host/modelName"
    static let serialNumber = "settings:/kef/host/serialNumber"
    static let firmwareVersion = "settings:/version"
    static let maximumVolume = "settings:/kef/host/maximumVolume"
    static let volumeLimitEnabled = "settings:/kef/host/volumeLimit"
    /// Action node creating an API user (secure API provisioning).
    static let addUser = "webserver:addUser"

    /// Paths followed through the event queue. `player:player/data/playTime` must never be
    /// added: it fires about every second while something plays. `speakerStatus` is left out
    /// because it lags `physicalSource` by seconds.
    static let followed = [volume, mute, physicalSource, deviceName, maximumVolume, volumeLimitEnabled]
}
