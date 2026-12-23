import Foundation
import IrnBruCore

// The caller owns both buffers. No path or decoded input crosses this boundary.
@_cdecl("bru_verify_catalog")
public func verifyCatalog(_ bytes: UnsafeRawPointer, _ size: Int, _ output: UnsafeMutableRawPointer, _ capacity: Int) -> Int {
    guard (1...ReviewedCatalog.limit).contains(size),
          let catalog = try? ReviewedCatalog(Data(bytes: bytes, count: size)),
          catalog.payload.count <= capacity else { return 0 }
    catalog.payload.copyBytes(to: output.assumingMemoryBound(to: UInt8.self), count: catalog.payload.count)
    return catalog.payload.count
}
