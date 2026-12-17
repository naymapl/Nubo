import Foundation
import CCurl

typealias CurlHandle = UnsafeMutableRawPointer

/// Per-request callbacks; passed to curl as user data.
final class CurlCallbacks {
    var onWrite: ((UnsafeRawBufferPointer) -> Bool)?
    var onRead: ((UnsafeMutableRawBufferPointer) -> Int)?   // bytes, 0 = EOF, -1 = abort
    var onProgress: ((Int64, Int64) -> Bool)?               // (downloaded, uploaded) → continue?
    var onDebug: ((curl_infotype, String) -> Void)?
}

private let writeCB: kc_data_cb = { ptr, size, nmemb, ud in
    let n = size * nmemb
    guard let ptr, let ud else { return n }
    let box = Unmanaged<CurlCallbacks>.fromOpaque(ud).takeUnretainedValue()
    guard let w = box.onWrite else { return n }
    return w(UnsafeRawBufferPointer(start: ptr, count: n)) ? n : 0
}

private let readCB: kc_data_cb = { ptr, size, nmemb, ud in
    guard let ptr, let ud else { return 0 }
    let box = Unmanaged<CurlCallbacks>.fromOpaque(ud).takeUnretainedValue()
    guard let r = box.onRead else { return 0 }
    let n = r(UnsafeMutableRawBufferPointer(start: ptr, count: size * nmemb))
    return n < 0 ? Int(kc_readfunc_abort()) : n
}

private let xferCB: kc_xfer_cb = { ud, _, dlnow, _, ulnow in
    guard let ud else { return 0 }
    let box = Unmanaged<CurlCallbacks>.fromOpaque(ud).takeUnretainedValue()
    guard let p = box.onProgress else { return 0 }
    return p(Int64(dlnow), Int64(ulnow)) ? 0 : 1
}

private let debugCB: kc_debug_cb = { _, type, data, size, ud in
    guard let ud, let data else { return 0 }
    let box = Unmanaged<CurlCallbacks>.fromOpaque(ud).takeUnretainedValue()
    guard let d = box.onDebug,
          type == CURLINFO_TEXT || type == CURLINFO_HEADER_IN || type == CURLINFO_HEADER_OUT else { return 0 }
    let bytes = UnsafeRawBufferPointer(start: data, count: size)
    let text = String(decoding: bytes, as: UTF8.self)
    d(type, text)
    return 0
}

enum Curl {
    static let initOnce: Void = { kc_global_init() }()

    static func setLong(_ h: CurlHandle, _ o: CURLoption, _ v: Int) { kc_setopt_long(h, o, v) }
    static func setOff(_ h: CurlHandle, _ o: CURLoption, _ v: Int64) { kc_setopt_off(h, o, curl_off_t(v)) }
    static func setString(_ h: CurlHandle, _ o: CURLoption, _ v: String) { kc_setopt_str(h, o, v) }
    static func setPointer(_ h: CurlHandle, _ o: CURLoption, _ v: UnsafeMutableRawPointer?) { kc_setopt_ptr(h, o, v) }

    static func install(_ h: CurlHandle, _ cb: CurlCallbacks) {
        let ud = Unmanaged.passUnretained(cb).toOpaque()
        if cb.onWrite != nil { kc_setopt_write(h, writeCB, ud) }
        if cb.onRead != nil { kc_setopt_read(h, readCB, ud) }
        if cb.onProgress != nil { kc_setopt_xfer(h, xferCB, ud) }
        if cb.onDebug != nil { kc_setopt_debug(h, debugCB, ud) }
    }

    static func errorString(_ code: CURLcode) -> String {
        String(cString: curl_easy_strerror(code))
    }
}

/// curl_slist built from raw byte strings (paths may use a non-UTF-8 encoding).
final class CurlSList {
    private(set) var list: UnsafeMutablePointer<curl_slist>?
    init(_ items: [Data]) {
        for item in items {
            var bytes = [CChar](repeating: 0, count: item.count + 1)
            item.withUnsafeBytes { raw in
                for i in 0..<item.count { bytes[i] = CChar(bitPattern: raw[i]) }
            }
            list = curl_slist_append(list, bytes)
        }
    }
    deinit { curl_slist_free_all(list) }
}
