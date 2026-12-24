import AVFoundation
import AudioToolbox

/// Tells the player which device its engine plays through, and when that may have changed.
///
/// `AVAudioEngineConfigurationChange` does not cover every change. When the default output changes, or a
/// device is unplugged, the engine's output unit moves to another device by itself. If that one has the same
/// format, the engine goes on running and posts nothing (T24, observed on macOS 27.3.1). The unit itself
/// reports each move, whatever caused it.
struct OutputDeviceMonitor: Sendable {
    /// Names the device that the engine's output unit uses, or nil when it cannot say.
    let currentDevice: @Sendable (AVAudioEngine) -> AudioDeviceID?
    /// Calls the handler on any thread whenever the output unit reports its device, and returns the action
    /// that ends this. A report can repeat, and one also follows a start of the engine on another device, so
    /// the handler has to compare the device.
    let observe: @Sendable (AVAudioEngine, @escaping @Sendable () -> Void) -> (() -> Void)

    /// Production's monitor, which asks the output unit of the engine.
    static let outputUnit = OutputDeviceMonitor(
        currentDevice: { engine in
            guard let unit = engine.outputNode.audioUnit else { return nil }
            var device = AudioDeviceID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size)
            return status == noErr && device != kAudioObjectUnknown ? device : nil
        },
        observe: { engine, handler in
            guard let unit = engine.outputNode.audioUnit else { return {} }
            // Never released: a report can still be on its way on another thread when the observation ends, and
            // the app makes one player for its whole life.
            let context = Unmanaged.passRetained(ReportHandler(handler)).toOpaque()
            AudioUnitAddPropertyListener(unit, kAudioOutputUnitProperty_CurrentDevice, reportHandlerCallback, context)
            return {
                AudioUnitRemovePropertyListenerWithUserData(
                    unit, kAudioOutputUnitProperty_CurrentDevice, reportHandlerCallback, context
                )
            }
        }
    )

    /// Carries the handler through the C callback's context pointer.
    private final class ReportHandler: Sendable {
        let handle: @Sendable () -> Void

        init(_ handle: @escaping @Sendable () -> Void) {
            self.handle = handle
        }
    }

    private static let reportHandlerCallback: AudioUnitPropertyListenerProc = { context, _, _, _, _ in
        Unmanaged<ReportHandler>.fromOpaque(context).takeUnretainedValue().handle()
    }
}
