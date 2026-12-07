import Foundation
import CoreAudio
import AudioToolbox

private func addr(_ sel: AudioObjectPropertySelector,
                  _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

enum CAHelp {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func defaultOutput() -> AudioDeviceID {
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(system, &a, 0, nil, &size, &id)
        return id
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel)
        var v: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let err = AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v)
        guard err == noErr, let s = v?.takeRetainedValue() else { return nil }
        return s as String
    }

    static func processObject(pid: pid_t) -> AudioObjectID {
        var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var p = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &obj)
        return obj
    }

    static func sampleRate(_ dev: AudioObjectID) -> Double {
        var a = addr(kAudioDevicePropertyNominalSampleRate)
        var sr: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &sr)
        return sr
    }

    static func streamCount(_ dev: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var a = addr(kAudioDevicePropertyStreams, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &a, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    static func makeIOBlock(_ dsp: DSP) -> AudioDeviceIOBlock {
        return { _, input, _, output, _ in dsp.process(input, output) }
    }
}

/// Captura todo el audio del sistema con un process tap (macOS 14.2+), lo silencia en origen,
/// lo procesa y lo reproduce en la salida por defecto (los auriculares).
@MainActor
final class AudioEngine: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var deviceName = "—"
    @Published private(set) var sampleRate: Double = 48000
    @Published private(set) var error: String?

    let dsp = DSP()

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var wantRunning = false
    private var listenerInstalled = false
    private var rebuildPending = false

    func start() {
        wantRunning = true
        installListener()
        build()
    }

    func stop() {
        wantRunning = false
        teardown()
        running = false
    }

    private func installListener() {
        guard !listenerInstalled else { return }
        listenerInstalled = true
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(CAHelp.system, &a, DispatchQueue.main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleRebuild() }
        }
    }

    private func scheduleRebuild() {
        let out = CAHelp.defaultOutput()
        deviceName = CAHelp.string(out, kAudioObjectPropertyName) ?? "—"
        guard wantRunning, !rebuildPending else { return }
        rebuildPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rebuildPending = false
                if self.wantRunning { self.build() }
            }
        }
    }

    private func fail(_ msg: String, _ err: OSStatus = 0) {
        error = err == 0 ? msg : "\(msg) (\(err))"
        HeadTrackingDiagnostics.record("audio engine failed: \(error ?? msg)")
        NSLog("VOID EQ: %@", error ?? "")
        teardown()
        running = false
    }

    private func build() {
        teardown()
        error = nil

        let out = CAHelp.defaultOutput()
        guard out != kAudioObjectUnknown, let outUID = CAHelp.string(out, kAudioDevicePropertyDeviceUID) else {
            return fail("SIN SALIDA DE AUDIO")
        }
        deviceName = CAHelp.string(out, kAudioObjectPropertyName) ?? "—"

        // Excluirnos del tap: si no, nuestra propia salida volvería a entrar (realimentación).
        let me = CAHelp.processObject(pid: getpid())
        guard me != kAudioObjectUnknown else { return fail("NO SE PUDO IDENTIFICAR EL PROCESO") }

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [me])
        desc.uuid = UUID()
        desc.name = "VOID EQ"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped

        var tap = AudioObjectID(kAudioObjectUnknown)
        var err = AudioHardwareCreateProcessTap(desc, &tap)
        guard err == noErr else { return fail("NO SE PUDO CREAR EL TAP", err) }
        tapID = tap

        let dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "VOID EQ",
            kAudioAggregateDeviceUIDKey: "voideq.agg." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        err = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg)
        guard err == noErr else { return fail("NO SE PUDO CREAR EL DISPOSITIVO", err) }
        aggID = agg

        let sr = CAHelp.sampleRate(agg)
        sampleRate = sr > 0 ? sr : CAHelp.sampleRate(out)
        dsp.setSampleRate(sampleRate)
        dsp.skipInputBuffers = CAHelp.streamCount(out, scope: kAudioObjectPropertyScopeInput)

        var pid: AudioDeviceIOProcID?
        err = AudioDeviceCreateIOProcIDWithBlock(&pid, agg, nil, CAHelp.makeIOBlock(dsp))
        guard err == noErr, let pid else { return fail("NO SE PUDO ABRIR EL AUDIO", err) }
        procID = pid

        err = AudioDeviceStart(agg, pid)
        guard err == noErr else { return fail("NO SE PUDO INICIAR", err) }
        running = true
        HeadTrackingDiagnostics.record("audio output started; device=\(deviceName); uid=\(outUID); sampleRate=\(Int(sampleRate)) Hz")
        NSLog("VOID EQ: running on %@ @ %.0f Hz (skip %d)", deviceName, sampleRate, dsp.skipInputBuffers)
    }

    private func teardown() {
        if aggID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggID, procID)
                AudioDeviceDestroyIOProcID(aggID, procID)
            }
            AudioHardwareDestroyAggregateDevice(aggID)
        }
        procID = nil
        aggID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }
}
