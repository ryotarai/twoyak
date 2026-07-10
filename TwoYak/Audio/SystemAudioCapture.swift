@preconcurrency import AVFoundation
import AppKit
import AudioToolbox
import CoreAudio
import Darwin

final class SystemAudioCapture: @unchecked Sendable {
    var onAudio: (@Sendable (AVAudioPCMBuffer) -> Void)?
    var onError: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "info.ryotarai.twoyak.process-tap", qos: .userInteractive)
    private var processTapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateDeviceID = AudioObjectID(kAudioObjectUnknown)
    private var deviceProcID: AudioDeviceIOProcID?

    static func availableApplications() async throws -> [CapturableApplication] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var applicationsByBundleIdentifier: [String: CapturableApplication] = [:]
        for application in NSWorkspace.shared.runningApplications where application.processIdentifier != ownPID {
            guard let bundleIdentifier = application.bundleIdentifier,
                  let name = application.localizedName,
                  !bundleIdentifier.isEmpty else { continue }
            applicationsByBundleIdentifier[bundleIdentifier] = CapturableApplication(
                bundleIdentifier: bundleIdentifier,
                name: name
            )
        }
        return applicationsByBundleIdentifier.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    func start(bundleIdentifier: String?) async throws {
        guard processTapID == kAudioObjectUnknown else { return }
        let description: CATapDescription
        if let bundleIdentifier {
            let objectIDs = try Self.audioProcessObjectIDs(forBundleIdentifier: bundleIdentifier)
            guard !objectIDs.isEmpty else { throw CaptureError.applicationNotRunning }
            description = CATapDescription(stereoMixdownOfProcesses: objectIDs)
        } else {
            let ownObjectID = try? Self.processObjectID(for: ProcessInfo.processInfo.processIdentifier)
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: ownObjectID.map { [$0] } ?? [])
        }

        description.name = "TwoYak Audio Tap"
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped

        var tapID = AudioObjectID(kAudioObjectUnknown)
        try Self.check(AudioHardwareCreateProcessTap(description, &tapID), operation: "create process tap")
        processTapID = tapID

        do {
            let outputDeviceID = try Self.readDefaultOutputDevice()
            let outputUID = try Self.readString(
                objectID: outputDeviceID,
                selector: kAudioDevicePropertyDeviceUID
            )
            let aggregateDescription: [String: Any] = [
                kAudioAggregateDeviceNameKey: "TwoYak Private Tap",
                kAudioAggregateDeviceUIDKey: "info.ryotarai.twoyak.aggregate.\(UUID().uuidString)",
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: description.uuid.uuidString
                ]]
            ]
            var aggregateID = AudioObjectID(kAudioObjectUnknown)
            try Self.check(
                AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateID),
                operation: "create aggregate device"
            )
            aggregateDeviceID = aggregateID

            var streamDescription: AudioStreamBasicDescription = try Self.read(
                objectID: tapID,
                selector: kAudioTapPropertyFormat,
                defaultValue: AudioStreamBasicDescription()
            )
            guard let format = AVAudioFormat(streamDescription: &streamDescription) else {
                throw CaptureError.invalidTapFormat
            }

            let ioBlock: AudioDeviceIOBlock = { [weak self] _, inputData, _, _, _ in
                guard let self,
                      let buffer = AVAudioPCMBuffer(
                        pcmFormat: format,
                        bufferListNoCopy: inputData,
                        deallocator: nil
                      ) else { return }
                self.onAudio?(buffer)
            }
            try Self.check(
                AudioDeviceCreateIOProcIDWithBlock(&deviceProcID, aggregateID, queue, ioBlock),
                operation: "create tap I/O callback"
            )
            try Self.check(
                AudioDeviceStart(aggregateID, deviceProcID),
                operation: "start process tap"
            )
        } catch {
            await stop()
            throw error
        }
    }

    func stop() async {
        if aggregateDeviceID != kAudioObjectUnknown {
            _ = AudioDeviceStop(aggregateDeviceID, deviceProcID)
            if let deviceProcID {
                _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, deviceProcID)
                self.deviceProcID = nil
            }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if processTapID != kAudioObjectUnknown {
            _ = AudioHardwareDestroyProcessTap(processTapID)
            processTapID = kAudioObjectUnknown
        }
    }

    deinit {
        if aggregateDeviceID != kAudioObjectUnknown {
            _ = AudioDeviceStop(aggregateDeviceID, deviceProcID)
            if let deviceProcID { _ = AudioDeviceDestroyIOProcID(aggregateDeviceID, deviceProcID) }
            _ = AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
        }
        if processTapID != kAudioObjectUnknown { _ = AudioHardwareDestroyProcessTap(processTapID) }
    }

    private static func processObjectID(for pid: pid_t) throws -> AudioObjectID {
        try read(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            defaultValue: AudioObjectID(kAudioObjectUnknown),
            qualifier: pid
        )
    }

    private static func audioProcessObjectIDs(forBundleIdentifier bundleIdentifier: String) throws -> [AudioObjectID] {
        let rootPIDs = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
                .map(\.processIdentifier)
        )
        guard !rootPIDs.isEmpty else { throw CaptureError.applicationNotRunning }

        let processObjects = try readAudioProcessObjectList()
        return processObjects.filter { objectID in
            guard let pid: pid_t = try? read(
                objectID: objectID,
                selector: kAudioProcessPropertyPID,
                defaultValue: -1
            ) else { return false }
            return rootPIDs.contains(pid) || isDescendant(pid, ofAny: rootPIDs)
        }
    }

    private static func readAudioProcessObjectList() throws -> [AudioObjectID] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        try check(
            AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size),
            operation: "read audio process list size"
        )
        var objects = [AudioObjectID](
            repeating: kAudioObjectUnknown,
            count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        try check(
            AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects),
            operation: "read audio process list"
        )
        return objects
    }

    private static func isDescendant(_ pid: pid_t, ofAny roots: Set<pid_t>) -> Bool {
        var current = pid
        var visited = Set<pid_t>()
        for _ in 0..<32 {
            guard current > 1, visited.insert(current).inserted else { return false }
            var info = proc_bsdinfo()
            let result = proc_pidinfo(
                current,
                PROC_PIDTBSDINFO,
                0,
                &info,
                Int32(MemoryLayout<proc_bsdinfo>.size)
            )
            guard result == MemoryLayout<proc_bsdinfo>.size else { return false }
            let parent = pid_t(info.pbi_ppid)
            if roots.contains(parent) { return true }
            current = parent
        }
        return false
    }

    private static func readDefaultOutputDevice() throws -> AudioDeviceID {
        try read(
            objectID: AudioObjectID(kAudioObjectSystemObject),
            selector: kAudioHardwarePropertyDefaultSystemOutputDevice,
            defaultValue: AudioDeviceID(kAudioObjectUnknown)
        )
    }

    private static func readString(objectID: AudioObjectID, selector: AudioObjectPropertySelector) throws -> String {
        let value: CFString = try read(objectID: objectID, selector: selector, defaultValue: "" as CFString)
        return value as String
    }

    private static func read<T>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        defaultValue: T
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size = UInt32(MemoryLayout<T>.size)
        var value = defaultValue
        try check(
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value),
            operation: "read Core Audio property \(selector)"
        )
        return value
    }

    private static func read<T, Q>(
        objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        defaultValue: T,
        qualifier: Q
    ) throws -> T {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var qualifier = qualifier
        var size = UInt32(MemoryLayout<T>.size)
        var value = defaultValue
        let status = withUnsafePointer(to: &qualifier) { qualifierPointer in
            AudioObjectGetPropertyData(
                objectID,
                &address,
                UInt32(MemoryLayout<Q>.size),
                qualifierPointer,
                &size,
                &value
            )
        }
        try check(status, operation: "translate process identifier")
        guard let objectID = value as? AudioObjectID, objectID != kAudioObjectUnknown else {
            throw CaptureError.applicationNotRunning
        }
        return value
    }

    private static func check(_ status: OSStatus, operation: String) throws {
        guard status == noErr else { throw CaptureError.coreAudio(operation, status) }
    }

    enum CaptureError: LocalizedError {
        case applicationNotRunning
        case invalidTapFormat
        case coreAudio(String, OSStatus)

        var errorDescription: String? {
            switch self {
            case .applicationNotRunning: "The selected application has no capturable audio process. Start playback and refresh the app list."
            case .invalidTapFormat: "Core Audio returned an invalid process tap format."
            case .coreAudio(let operation, let status): "Could not \(operation) (OSStatus \(status))."
            }
        }
    }
}
