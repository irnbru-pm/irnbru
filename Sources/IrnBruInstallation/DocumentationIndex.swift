import CProcessInfo
import Darwin
import Foundation

enum DocumentationIndex {
    static let providers = ["docbook", "docbook-xsl"]

    static func catalog(providers: [BottlePlan.Generation], base: URL) throws -> Data {
        guard !providers.isEmpty else { return Data() }
        let catalog = XMLElement(name: "catalog", uri: "urn:oasis:names:tc:entity:xmlns:xml:catalog")
        catalog.addNamespace(XMLNode.namespace(withName: "", stringValue: "urn:oasis:names:tc:entity:xmlns:xml:catalog") as! XMLNode)
        catalog.addAttribute(XMLNode.attribute(withName: "prefer", stringValue: "public") as! XMLNode)
        func add(_ name: String, _ attributes: [(String, String)]) {
            let entry = XMLElement(name: name)
            for (key, value) in attributes {
                entry.addAttribute(XMLNode.attribute(withName: key, stringValue: value) as! XMLNode)
            }
            catalog.addChild(entry)
        }
        for provider in providers {
            let name = provider.identity.name
            let keg = try base.appendingPathComponent("pkg/" + name + "/" + provider.manifest.directory)
            let files = Set(provider.manifest.entries.filter { $0.kind == "file" }.map(\.path))
            if name == "docbook" {
                let catalogs = files.filter { path in
                    let parts = path.components(separatedBy: "/")
                    return parts.count == 4 && parts.prefix(2).elementsEqual(["docbook", "xml"]) &&
                        parts[3] == "catalog.xml" && PreparedGeneration.component(parts[2])
                }
                guard !catalogs.isEmpty else { throw BottlePlan.invalid() }
                // The upstream catalog prefers DocBook 4.2 when identifiers overlap.
                let first = "docbook/xml/4.2/catalog.xml"
                for path in (catalogs.contains(first) ? [first] : []) + catalogs.subtracting([first]).sorted() {
                    add("nextCatalog", [("catalog", keg.appendingPathComponent(path).absoluteString)])
                }
            } else {
                let version = provider.identity.version.components(separatedBy: "_")[0]
                for (legacy, current) in [("xsl", "xsl-nons"), ("xsl-ns", "xsl")] {
                    let path = "docbook-" + legacy
                    guard files.contains(path + "/catalog.xml") else { throw BottlePlan.invalid() }
                    let stylesheet = keg.appendingPathComponent(path, isDirectory: true)
                    add("nextCatalog", [("catalog", stylesheet.appendingPathComponent("catalog.xml").absoluteString)])
                    for url in ["https://cdn.docbook.org/release/" + current, "http://docbook.sourceforge.net/release/" + legacy] {
                        for release in [version, "current"] {
                            let prefix = url + "/" + release + "/"
                            add("rewriteSystem", [("systemIdStartString", prefix), ("rewritePrefix", stylesheet.absoluteString)])
                            add("rewriteURI", [("uriStartString", prefix), ("rewritePrefix", stylesheet.absoluteString)])
                        }
                    }
                }
            }
        }
        let document = XMLDocument(rootElement: catalog)
        document.version = "1.0"
        document.characterEncoding = "UTF-8"
        return document.xmlData(options: [.nodePrettyPrint])
    }
}

extension InstallationStore {
    // Feed plain manuals to install-info. GNU install-info would otherwise invoke
    // a shell when it identifies compressed input.
    func infoIndexInvocations(in scratch: String, parent: Int32, output: String, inputs: [String: String],
                              profile: String, uid: uid_t, gid: gid_t) throws -> [String] {
        var invocations: [String] = []
        for leaf in inputs.keys.sorted() {
            var path = scratch + "/" + leaf
            if leaf.hasSuffix(".gz") {
                let plain = String(leaf.dropLast(3))
                if inputs[plain] != nil { continue }
                let expanded = try directory("expanded-info", at: parent)
                defer { close(expanded) }
                var bytes = [CChar](repeating: 0, count: Int(IRNBRU_MAX_INDEX_OUTPUT_BYTES))
                let arguments = "-d\n-c\n" + path
                let count = av_run_index_tool("/usr/bin/gzip", profile, "DYLD_LIBRARY_PATH=", arguments, uid, gid,
                                              &bytes, Int32(bytes.count))
                guard count >= 0 else { throw InstallError.message("Cannot decompress Info manual \(leaf) (status \(count)).") }
                try treeWrite(plain, parent: expanded, bytes: Data(bytes: bytes, count: Int(count)), mode: 0o444)
                path = scratch + "/expanded-info/" + plain
            }
            invocations.append("--quiet\n" + path + "\n" + output)
        }
        return invocations
    }
}
