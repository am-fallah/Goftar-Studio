import Foundation
import Darwin

/// Only a successfully transcribed import needs a managed copy. Prefer an APFS
/// clone, then copy across volumes in cancellable chunks off the main actor.
public enum ManagedMedia {
    public static func copy(_ source: URL, token: CancelToken) async throws -> URL {
        try AudioDecoder.check(token)
        try AppPaths.ensure()
        let ext = source.pathExtension
        let target = AppPaths.mediaDir.appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext.isEmpty ? "media" : ext)
        if clonefile(source.path, target.path, 0) == 0 { return target }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let fd = open(target.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AudioError.storage }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
                try AudioDecoder.check(token)
                try output.write(contentsOf: data)
            }
            try output.close()
            return target
        } catch {
            try? output.close()
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
