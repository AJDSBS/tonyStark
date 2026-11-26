import Darwin
import Diagnostics
import Foundation

// The signal handler runs while the process is damaged, so it may call only async-signal-safe functions:
// open, write, close, time, backtrace (warmed up at install) and raise. It allocates nothing. Everything
// it needs is built at launch and kept in these raw buffers.
private var pendingPath: UnsafeMutablePointer<CChar>?
private var preambleBuffer: UnsafeMutablePointer<CChar>?
private var preambleCount = 0
private var scratch: UnsafeMutablePointer<CChar>?
private var frameBuffer: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
private var exceptionRecorded = false
private let scratchCapacity = 4096
private let frameCapacity = 64

private func put(_ text: StaticString, _ buffer: UnsafeMutablePointer<CChar>, _ offset: inout Int) {
    text.withUTF8Buffer { source in
        for byte in source { buffer[offset] = CChar(bitPattern: byte); offset += 1 }
    }
}

private func putNumber(_ value: UInt, radix: UInt, _ buffer: UnsafeMutablePointer<CChar>, _ offset: inout Int) {
    var digits = 0
    var probe = value
    repeat { digits += 1; probe /= radix } while probe > 0
    var remaining = value
    var index = offset + digits - 1
    repeat {
        let digit = Int(remaining % radix)
        buffer[index] = CChar(bitPattern: UInt8(digit < 10 ? 48 + digit : 87 + digit))
        remaining /= radix
        index -= 1
    } while remaining > 0
    offset += digits
}

private func crashSignalHandler(_ signalNumber: Int32) {
    if !exceptionRecorded, let path = pendingPath, let preamble = preambleBuffer, let scratch, let frames = frameBuffer {
        let descriptor = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        if descriptor >= 0 {
            _ = write(descriptor, preamble, preambleCount)
            var length = 0
            put("signal=", scratch, &length)
            putNumber(UInt(signalNumber), radix: 10, scratch, &length)
            put("\ntime=", scratch, &length)
            putNumber(UInt(max(time(nil), 0)), radix: 10, scratch, &length)
            put("\n", scratch, &length)
            let count = Int(backtrace(frames, Int32(frameCapacity)))
            var index = 0
            while index < count && length + 40 < scratchCapacity {
                put("frame=0x", scratch, &length)
                putNumber(UInt(bitPattern: frames[index]), radix: 16, scratch, &length)
                put("\n", scratch, &length)
                index += 1
            }
            _ = write(descriptor, scratch, length)
            close(descriptor)
        }
    }
    signal(signalNumber, SIG_DFL)
    raise(signalNumber)
}

private var exceptionContext: (store: CrashReportStore, base: UInt64?, end: UInt64?, version: String?, build: String?, revision: String?)?

private func recordUncaughtException(_ exception: NSException) {
    guard let context = exceptionContext else { return }
    exceptionRecorded = true
    let frames = exception.callStackReturnAddresses.map { $0.uint64Value }
    let text = CrashRecordFormat.record(kind: .exception, time: Date(), exception: exception.name.rawValue, frames: frames,
                                        base: context.base, end: context.end,
                                        version: context.version, build: context.build, revision: context.revision)
    try? text.write(to: context.store.pendingFile, atomically: false, encoding: .utf8)
}

/// Writes a small local record when the app crashes. Nothing here sends anything anywhere.
enum CrashHandler {
    static func install(store: CrashReportStore, info: [String: Any]? = Bundle.main.infoDictionary) {
        try? FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let version = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        let revision = info?["TonyStarkBuildRevision"] as? String

        var base: UInt64?
        var end: UInt64?
        if let header = _dyld_get_image_header(0) {
            var size: UInt = 0
            let header64 = UnsafeRawPointer(header).assumingMemoryBound(to: mach_header_64.self)
            if getsegmentdata(header64, "__TEXT", &size) != nil {
                base = UInt64(UInt(bitPattern: header))
                end = base.map { $0 + UInt64(size) }
            }
        }
        exceptionContext = (store, base, end, version, build, revision)

        pendingPath = strdup(store.pendingFile.path)
        let preamble = CrashRecordFormat.preamble(kind: .signal, base: base, end: end, version: version, build: build, revision: revision)
        let preambleCopy = strdup(preamble)
        preambleBuffer = preambleCopy
        preambleCount = preambleCopy.map { strlen($0) } ?? 0
        scratch = UnsafeMutablePointer<CChar>.allocate(capacity: scratchCapacity)
        frameBuffer = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: frameCapacity)
        _ = backtrace(frameBuffer, Int32(frameCapacity))

        let stackSize = 64 * 1024
        var alternateStack = stack_t(ss_sp: malloc(stackSize), ss_size: stackSize, ss_flags: 0)
        sigaltstack(&alternateStack, nil)
        for number in [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGFPE, SIGTRAP] {
            var action = sigaction()
            action.__sigaction_u.__sa_handler = crashSignalHandler
            sigemptyset(&action.sa_mask)
            action.sa_flags = SA_ONSTACK | SA_RESETHAND
            sigaction(number, &action, nil)
        }
        NSSetUncaughtExceptionHandler(recordUncaughtException)
    }
}
