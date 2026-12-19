import Darwin
import Foundation
import Network
import SwiftData
import SwiftUI
import UIKit

/// A tiny web server, running only while the Wi-Fi Transfer screen is open.
/// A computer on the same Wi-Fi opens the shown address and drops songs on
/// the page; they're saved into "Wi-Fi Uploads" and imported from there.
final class WiFiTransferServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "mucic.wifi-transfer")
    private var listener: NWListener?
    let uploadFolder = URL.documentsDirectory.appending(path: "Wi-Fi Uploads", directoryHint: .isDirectory)

    /// Called on a background queue with the saved file's name.
    var onFileReceived: (@Sendable (String) -> Void)?
    /// Called on a background queue when the listener is ready, waiting or failed.
    /// Network.framework reports a busy port here, not by throwing.
    var onState: (@Sendable (NWListener.State) -> Void)?

    static let allowedExtensions = ImportHelpers.audioExtensions.union(["lrc"])

    func start(port: UInt16) throws {
        try? FileManager.default.createDirectory(at: uploadFolder, withIntermediateDirectories: true)
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw URLError(.badURL) }
        let l = try NWListener(using: params, on: nwPort)
        l.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            HTTPConnection(connection: connection, server: self).start(on: self.queue)
        }
        l.stateUpdateHandler = { [weak self] state in self?.onState?(state) }
        l.start(queue: queue)
        listener = l
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    /// The phone's address on the Wi-Fi network.
    static func wifiAddress() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var fallback: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = ptr.pointee
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if name == "en0" { return ip }
            if name.hasPrefix("en"), !ip.hasPrefix("169.254") { fallback = ip }
        }
        return fallback
    }

    /// A unique, safe file name inside the upload folder.
    func destination(for rawName: String) -> URL? {
        let base = (rawName as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let ext = (base as NSString).pathExtension.lowercased()
        guard !base.isEmpty, Self.allowedExtensions.contains(ext) else { return nil }
        var url = uploadFolder.appending(path: base)
        let stem = (base as NSString).deletingPathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = uploadFolder.appending(path: "\(stem) \(n).\(ext)")
            n += 1
        }
        return url
    }
}

/// One browser request: GET / for the page, POST /upload?name=… for a file
/// (the raw file is the request body, streamed straight to disk).
private final class HTTPConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let server: WiFiTransferServer
    private var header = Data()
    private var handle: FileHandle?
    private var tempURL: URL?
    private var finalURL: URL?
    private var remaining = 0
    private var writeFailed = false
    private var retainSelf: HTTPConnection?

    init(connection: NWConnection, server: WiFiTransferServer) {
        self.connection = connection
        self.server = server
    }

    func start(on queue: DispatchQueue) {
        retainSelf = self
        connection.start(queue: queue)
        readHeader()
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, done, error in
            if let data { header.append(data) }
            if let end = header.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: header[..<end.lowerBound], as: UTF8.self)
                let body = Data(header[end.upperBound...])
                route(head: head, body: body)
            } else if error != nil || done || header.count > 65_536 {
                close()
            } else {
                readHeader()
            }
        }
    }

    private func route(head: String, body: Data) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return respond(400, "text/plain", Data("Bad request".utf8)) }
        let method = String(parts[0])
        let target = URLComponents(string: "http://phone" + parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        switch (method, target?.path ?? "/") {
        case ("GET", "/"), ("GET", "/index.html"):
            respond(200, "text/html; charset=utf-8", Data(Self.page.utf8))
        case ("POST", "/upload"):
            let name = target?.queryItems?.first { $0.name == "name" }?.value ?? ""
            guard let length = Int(headers["content-length"] ?? ""), length > 0,
                  let dest = server.destination(for: name) else {
                return respond(400, "application/json", Data(#"{"ok":false,"error":"Not an audio file"}"#.utf8))
            }
            let free = (try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? .max
            guard Int64(length) < free - 200_000_000 else {
                return respond(507, "application/json", Data(#"{"ok":false,"error":"Not enough space on the iPhone"}"#.utf8))
            }
            let temp = server.uploadFolder.appending(path: ".\(UUID().uuidString).part")
            FileManager.default.createFile(atPath: temp.path, contents: nil)
            guard let h = try? FileHandle(forWritingTo: temp) else {
                return respond(500, "application/json", Data(#"{"ok":false}"#.utf8))
            }
            handle = h
            tempURL = temp
            finalURL = dest
            remaining = length
            write(body)
            if writeFailed { abortUpload() } else if remaining <= 0 { finishUpload() } else { readBody() }
        default:
            respond(404, "text/plain", Data("Not found".utf8))
        }
    }

    private func readBody() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, done, error in
            if let data { write(data) }
            if writeFailed {
                abortUpload()
            } else if remaining <= 0 {
                finishUpload()
            } else if error != nil || done {
                abortUpload()
            } else {
                readBody()
            }
        }
    }

    private func write(_ data: Data) {
        guard remaining > 0, !data.isEmpty else { return }
        let chunk = data.prefix(remaining)
        do {
            try handle?.write(contentsOf: chunk)
        } catch {
            writeFailed = true  // e.g. the phone ran out of space
        }
        remaining -= chunk.count
    }

    private func finishUpload() {
        try? handle?.close()
        handle = nil
        guard let temp = tempURL, let dest = finalURL,
              (try? FileManager.default.moveItem(at: temp, to: dest)) != nil else {
            return abortUpload()
        }
        server.onFileReceived?(dest.lastPathComponent)
        respond(200, "application/json", Data(#"{"ok":true}"#.utf8))
    }

    private func abortUpload() {
        try? handle?.close()
        handle = nil
        if let temp = tempURL { try? FileManager.default.removeItem(at: temp) }
        respond(500, "application/json", Data(#"{"ok":false}"#.utf8))
    }

    private func respond(_ status: Int, _ type: String, _ body: Data) {
        let reason = [200: "OK", 400: "Bad Request", 404: "Not Found", 500: "Server Error", 507: "Insufficient Storage"][status] ?? "OK"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { [self] _ in close() })
    }

    private func close() {
        connection.cancel()
        retainSelf = nil
    }

    static let page = """
    <!DOCTYPE html>
    <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
    <title>mucic · Wi-Fi Transfer</title>
    <style>
    :root{color-scheme:dark}*{box-sizing:border-box}
    body{margin:0;min-height:100vh;background:#090a0c;color:#eef2f2;font:16px/1.5 -apple-system,Segoe UI,Roboto,sans-serif;display:flex;justify-content:center}
    main{width:min(720px,100%);padding:48px 20px}
    h1{font-size:44px;margin:0 0 4px;color:#4fd9cc;letter-spacing:-1px}
    p{color:#9aa3a6;margin:0 0 28px}
    #drop{border:2px dashed #2a3a3a;border-radius:20px;padding:56px 20px;text-align:center;cursor:pointer;transition:.2s;background:#0f1314}
    #drop.over{border-color:#4fd9cc;background:#0f1f1e}
    #drop b{display:block;font-size:20px;margin-bottom:6px}
    button{margin-top:14px;font:600 15px inherit;padding:12px 20px;border-radius:12px;border:0;background:#4fd9cc;color:#062220;cursor:pointer}
    ul{list-style:none;padding:0;margin:28px 0 0}
    li{background:#121617;border-radius:12px;padding:12px 14px;margin-bottom:8px}
    .row{display:flex;justify-content:space-between;gap:12px}
    .name{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    .bar{height:4px;background:#1f2a2a;border-radius:4px;margin-top:8px;overflow:hidden}
    .bar i{display:block;height:100%;width:0;background:#4fd9cc;transition:width .2s}
    .done{color:#4fd9cc}.fail{color:#ff6b6b}
    </style></head><body><main>
    <h1>mucic</h1>
    <p>Drop songs here to send them to your iPhone. MP3, M4A, FLAC, WAV, AIFF, and .lrc lyrics. Keep the Wi-Fi Transfer screen open on the phone.</p>
    <div id="drop"><b>Drop music files here</b>or<br><button type="button" id="pick">Choose files</button>
    <input id="file" type="file" multiple accept="audio/*,.mp3,.m4a,.flac,.wav,.aif,.aiff,.lrc" hidden></div>
    <ul id="list"></ul>
    </main><script>
    const drop=document.getElementById('drop'),input=document.getElementById('file'),list=document.getElementById('list');
    const queue=[];let busy=false;
    document.getElementById('pick').onclick=e=>{e.stopPropagation();input.click()};
    drop.onclick=()=>input.click();
    input.onchange=()=>{add(input.files);input.value=''};
    ['dragenter','dragover'].forEach(t=>drop.addEventListener(t,e=>{e.preventDefault();drop.classList.add('over')}));
    ['dragleave','drop'].forEach(t=>drop.addEventListener(t,e=>{e.preventDefault();drop.classList.remove('over')}));
    drop.addEventListener('drop',e=>add(e.dataTransfer.files));
    function add(files){for(const f of files){const li=document.createElement('li');
      li.innerHTML='<div class="row"><span class="name"></span><span class="st">Waiting</span></div><div class="bar"><i></i></div>';
      li.querySelector('.name').textContent=f.name;list.prepend(li);queue.push({f,li})}next()}
    function next(){if(busy||!queue.length)return;busy=true;const {f,li}=queue.shift();
      const st=li.querySelector('.st'),bar=li.querySelector('i'),x=new XMLHttpRequest();
      x.open('POST','/upload?name='+encodeURIComponent(f.name));
      x.upload.onprogress=e=>{if(e.lengthComputable){const p=Math.round(e.loaded/e.total*100);bar.style.width=p+'%';st.textContent=p+'%'}};
      x.onload=()=>{const ok=x.status==200;let msg='Failed';try{const j=JSON.parse(x.responseText);if(j.error)msg=j.error}catch(e){}st.textContent=ok?'Sent ✓':msg;st.className='st '+(ok?'done':'fail');bar.style.width='100%';busy=false;next()};
      x.onerror=()=>{st.textContent='Failed. Is the phone screen still open?';st.className='st fail';busy=false;next()};
      x.send(f)}
    </script></body></html>
    """
}

/// The screen that runs the server and shows the address to open.
struct WiFiTransferView: View {
    @Environment(LibraryImporter.self) private var importer
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var server = WiFiTransferServer()
    @State private var address: String?
    @State private var problem: String?
    @State private var received: [String] = []
    @State private var scanTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    Image(systemName: "wifi")
                        .font(.system(size: 56, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .symbolEffect(.pulse, options: .repeating, isActive: address != nil)
                        .padding(.top, 24)
                    if let address {
                        VStack(spacing: 8) {
                            Text("On your computer, open this in a browser:")
                                .foregroundStyle(.secondary)
                            Text(address)
                                .font(.system(.title2, design: .monospaced).weight(.semibold))
                                .foregroundStyle(Theme.accent)
                                .textSelection(.enabled)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            Text("Then drag your songs onto the page. Both devices must be on the same Wi-Fi. Keep this screen open until it's done.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 24)
                        }
                    } else if let problem {
                        Text(problem).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal)
                        Button("Try Again") { start() }.buttonStyle(.bordered)
                    } else {
                        ProgressView()
                    }

                    if importer.isImporting {
                        Label(importer.status, systemImage: "arrow.down.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if let r = importer.lastResult {
                        Label(r, systemImage: "checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(Theme.accent)
                    }

                    if !received.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Received").font(.headline)
                            ForEach(Array(received.prefix(50).enumerated()), id: \.offset) { _, name in
                                Label(name, systemImage: "music.note")
                                    .font(.subheadline)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.horizontal)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .themed()
            .navigationTitle("Wi-Fi Transfer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear(perform: start)
        // iOS stops the listener while mucic is in the background.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { start() }
        }
        .onDisappear {
            server.stop()
            scanTask?.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
            importer.scanForNewFiles(context: context)
        }
    }

    private func start() {
        problem = nil
        guard let ip = WiFiTransferServer.wifiAddress() else {
            problem = "Your iPhone isn't on Wi-Fi. Connect to the same Wi-Fi as your computer and try again."
            return
        }
        server.stop()
        server.onFileReceived = { name in
            Task { @MainActor in
                received.insert(name, at: 0)
                scheduleImport()
            }
        }
        address = nil
        tryPort(0, ip: ip)
    }

    private static let ports: [UInt16] = [8080, 8081, 8888, 9090]

    /// Starts on the first free port. The address is shown only once the
    /// listener is really ready.
    private func tryPort(_ i: Int, ip: String) {
        guard i < Self.ports.count else {
            address = nil
            problem = "Couldn't start Wi-Fi Transfer. Try closing and reopening mucic."
            return
        }
        let port = Self.ports[i]
        server.onState = { state in
            Task { @MainActor in
                switch state {
                case .ready:
                    address = "http://\(ip):\(port)"
                    problem = nil
                    UIApplication.shared.isIdleTimerDisabled = true
                case .failed:
                    server.stop()
                    tryPort(i + 1, ip: ip)
                case .waiting:
                    address = nil
                    problem = "Wi-Fi Transfer can't use the network. Check Settings › Privacy & Security › Local Network › mucic is on, then come back here."
                default:
                    break
                }
            }
        }
        do {
            try server.start(port: port)
        } catch {
            tryPort(i + 1, ip: ip)
        }
    }

    /// Imports a couple of seconds after the last file arrives.
    private func scheduleImport() {
        scanTask?.cancel()
        scanTask = Task {
            try? await Task.sleep(for: .seconds(2))
            while importer.isImporting && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled else { return }
            importer.scanForNewFiles(context: context)
        }
    }
}
