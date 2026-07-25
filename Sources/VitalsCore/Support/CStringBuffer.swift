import Foundation

/// Decodes a NUL-terminated C buffer that a system call filled in.
///
/// The system calls in this package all write into fixed-size buffers and report a
/// length, but the useful string ends at the first NUL rather than at the buffer's
/// end. Doing that in one place keeps every call site from re-deriving it.
func decodeCString(_ buffer: [CChar]) -> String {
    let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    return String(decoding: bytes, as: UTF8.self)
}
