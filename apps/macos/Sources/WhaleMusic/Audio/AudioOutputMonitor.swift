import AppKit
import CoreAudio

/// 监听默认输出以及同一声卡上的有线插孔。只在私人输出断开时暂停，连接新设备由系统接管。
@MainActor
final class AudioOutputMonitor {
    private let onDisconnect: () -> Void
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var output = AudioObjectID(kAudioObjectUnknown)
    private var privateOutput = false
    private var defaultAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private var jackAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyJackIsConnected,
        mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private var listener: AudioObjectPropertyListenerBlock?

    init(onDisconnect: @escaping () -> Void) {
        self.onDisconnect = onDisconnect
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
        listener = changed
        AudioObjectAddPropertyListenerBlock(system, &defaultAddress, .main, changed)
        refresh()
    }

    deinit {
        if let listener {
            AudioObjectRemovePropertyListenerBlock(system, &defaultAddress, .main, listener)
            if output != kAudioObjectUnknown {
                AudioObjectRemovePropertyListenerBlock(output, &jackAddress, .main, listener)
            }
        }
    }

    private func read(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> UInt32? {
        var address = address
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    /// 唤醒时也主动读取一次，处理睡眠期间断开耳机、系统通知稍后才到的情况。
    func refresh() {
        guard let device = read(system, defaultAddress), let listener else { return }
        if device != output {
            if output != kAudioObjectUnknown {
                AudioObjectRemovePropertyListenerBlock(output, &jackAddress, .main, listener)
            }
            output = device
            if device != kAudioObjectUnknown {
                AudioObjectAddPropertyListenerBlock(device, &jackAddress, .main, listener)
            }
        }
        let transport = read(device, AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain))
        let wasPrivate = privateOutput
        privateOutput = transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE || read(device, jackAddress) == 1
        if wasPrivate && !privateOutput { onDisconnect() }
    }
}
