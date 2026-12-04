// Reads file paths on stdin; prints "<status>\t<path>" for each, using the cloud provider's own upload state.
// status: uploaded | uploading | waiting | missing | local | error:<message>
import Foundation

let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey,
                                 .ubiquitousItemIsUploadingKey, .ubiquitousItemUploadingErrorKey]
while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty else { continue }
    let url = URL(fileURLWithPath: line)
    var status = "missing"
    if FileManager.default.fileExists(atPath: line) {
        if let v = try? url.resourceValues(forKeys: keys) {
            if v.isUbiquitousItem != true { status = "local" }   // not a cloud folder: on disk is final
            else if let e = v.ubiquitousItemUploadingError {
                status = "error:" + e.localizedDescription.replacingOccurrences(of: "\n", with: " ")
            } else if v.ubiquitousItemIsUploaded == true { status = "uploaded" }
            else if v.ubiquitousItemIsUploading == true { status = "uploading" }
            else { status = "waiting" }
        } else { status = "error:cannot read status" }
    }
    print("\(status)\t\(line)")
}
