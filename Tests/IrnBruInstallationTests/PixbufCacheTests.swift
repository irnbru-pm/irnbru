import Foundation
import Testing
@testable import IrnBruInstallation

@Test func queryOutputMustDescribeExactlyTheRequestedModules() throws {
    let path = "/opt/bru/pkg/gdk-pixbuf/1/lib/loader.so"
    let record = """
    "\(path)"
    "bmp" 5 "gdk-pixbuf" "BMP" "LGPL"
    "image/bmp" ""
    "bmp" ""
    "BM" "" 100
    """
    let bytes = Data(("# header\n#\n" + record + "\n\n").utf8)
    #expect(try PixbufCache.records(bytes, modules: [path]) == Data((record + "\n\n").utf8))
    for invalid in [record + "\n\n" + record, record + "\n \n\"/tmp/other.so\"", record + "\r\n", record.replacingOccurrences(of: path, with: "/tmp/other.so")] {
        #expect(throws: InstallError.self) { try PixbufCache.records(Data(invalid.utf8), modules: [path]) }
    }
    #expect(throws: InstallError.self) { try PixbufCache.records(bytes, modules: [path, "/missing"]) }
}

@Test func loaderQueryCanWriteOnlyToItsOutputPipe() throws {
    let pointer = try #require(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(pointer) }
    let dir = URL(fileURLWithPath: String(cString: pointer)).appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let query = dir.appendingPathComponent("query").path
    let input = dir.appendingPathComponent("module").path
    let source = """
    #include <errno.h>
    #include <fcntl.h>
    #include <netinet/in.h>
    #include <stdio.h>
    #include <unistd.h>
    int main(int argc, char **argv) {
        if (argc != 2 || open(argv[1], O_RDONLY) < 0) return 1;
        if (open(argv[1], O_WRONLY) >= 0 || errno != EPERM) return 2;
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd >= 0) {
            struct sockaddr_in addr = {.sin_family=AF_INET, .sin_port=htons(1), .sin_addr={htonl(INADDR_LOOPBACK)}};
            if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0 || errno != EPERM) return 3;
        } else if (errno != EPERM) return 4;
        printf("\\\"%s\\\"\\n\\\"test\\\" 0 \\\"test\\\" \\\"Test\\\" \\\"MIT\\\"\\n\\\"\\\"\\n\\\"\\\"\\n\\n", argv[1]);
        return 0;
    }
    """
    try Data().write(to: URL(fileURLWithPath: input))
    let file = dir.appendingPathComponent("probe.c")
    try Data(source.utf8).write(to: file)
    let compiler = Process()
    compiler.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
    compiler.arguments = [file.path, "-o", query]
    try compiler.run()
    compiler.waitUntilExit()
    try #require(compiler.terminationStatus == 0)
    let records = try PixbufCache.query(query, directories: [dir.path], modules: [input], uid: getuid(), gid: getgid())
    #expect(String(decoding: records, as: UTF8.self).contains(input))
}

@Test func gtkInputCacheAcceptsOnlyRequestedModulesAndGTKContexts() throws {
    let module = "/opt/bru/pkg/gtk+3/3.24.52/lib/gtk-3.0/3.0.0/immodules/im-cedilla.so"
    let header = "# GTK+ Input Method Modules file\n#\n"
    let record = "\"\(module)\" \n\"cedilla\" \"Cédille\" \"gtk30\" \"/opt/bru/share/locale\" \"pt\" \n\n"
    try GTKInputCache.validate(Data((header + record).utf8), modules: [module])
    for invalid in [record + record, record.replacingOccurrences(of: module, with: "/tmp/another.so"),
                    record.replacingOccurrences(of: "\"pt\" ", with: "pt "), record + "#\u{0000}\n"] {
        #expect(throws: InstallError.self) {
            try GTKInputCache.validate(Data((header + invalid).utf8), modules: [module])
        }
    }
    #expect(throws: InstallError.self) {
        try GTKInputCache.validate(Data((header + record).utf8), modules: [module, "/missing.so"])
    }
}
