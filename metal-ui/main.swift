import Cocoa
import Metal
import MetalKit
import Darwin

private let shaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

struct Uniforms {
    float2 scale;
    int flipY;
    int pad;
};

vertex VertexOut vs_main(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
    const float2 pos[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
    };
    const float2 uvTopDown[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut out;
    out.position = float4(pos[vid] * u.scale, 0.0, 1.0);
    float2 uv = uvTopDown[vid];
    if (u.flipY != 0) {
        uv.y = 1.0 - uv.y;
    }
    out.uv = uv;
    return out;
}

fragment float4 fs_main(VertexOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float4 c = tex.sample(s, in.uv);
    return float4(c.rgb, 1.0);
}
"""

struct Uniforms {
    var scale: SIMD2<Float>
    var flipY: Int32
    var pad: Int32 = 0
}

final class MetalEmulatorView: MTKView, MTKViewDelegate {
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var sharedBuffer: MTLBuffer?
    private var frameTexture: MTLTexture?
    private var zeroCopyActive: Bool = false

    private let stateLock = NSLock()
    private var frameWidth: Int = 0
    private var frameHeight: Int = 0
    private var emuRotation: UInt32 = 0
    private var latestSeq: UInt32 = 0
    private var drawnSeq: UInt32 = 0

    // Panel natural dimensions (portrait unrotated), inferred from frame dimensions
    private var naturalWidth: Int = 1440
    private var naturalHeight: Int = 3200

    // Toggleable vertical flip (Cmd+V) if needed; Android gfxstream MMAP RGBA8888 is top-down
    var flipY: Bool = false {
        didSet { needsDisplay = true }
    }

    var emuClient: OpaquePointer?
    var onStatsUpdate: ((Int, Int, Double, Bool) -> Void)?
    var onOrientationChanged: ((Bool) -> Void)?
    private var lastIsLandscape: Bool?
    private var manualLandscape: Bool = false

    private var fpsFrameCount: Int = 0
    private var fpsLastTime: CFTimeInterval = CACurrentMediaTime()
    private var lastScale: SIMD2<Float> = SIMD2<Float>(1, 1)
    private var isMouseDown: Bool = false

    init(frame: NSRect, device: MTLDevice) {
        guard let queue = device.makeCommandQueue() else {
            fatalError("Failed to create Metal command queue")
        }
        self.commandQueue = queue

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: shaderSource, options: nil)
        } catch {
            fatalError("Failed to compile Metal shaders: \(error)")
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "vs_main")
        desc.fragmentFunction = library.makeFunction(name: "fs_main")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        do {
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            fatalError("Failed to create pipeline state: \(error)")
        }

        super.init(frame: frame, device: device)
        self.colorPixelFormat = .bgra8Unorm
        self.clearColor = MTLClearColor(red: 0.05, green: 0.05, blue: 0.06, alpha: 1.0)
        // Event-driven rendering: 0% GPU/CPU when idle, instant frame presentation on new seq
        self.isPaused = true
        self.enableSetNeedsDisplay = true
        self.framebufferOnly = true
        self.delegate = self

        if let layer = self.layer as? CAMetalLayer {
            layer.displaySyncEnabled = true
            layer.maximumDrawableCount = 3
        }
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    func attachSharedMemory(ptr: UnsafeMutableRawPointer, size: Int) {
        guard let dev = self.device else { return }
        self.sharedBuffer = dev.makeBuffer(bytesNoCopy: ptr, length: size, options: .storageModeShared, deallocator: nil)
    }

    func handleIncomingFrame(_ info: EmuFrameInfo) {
        stateLock.lock()
        let w = Int(info.width)
        let h = Int(info.height)
        frameWidth = w
        frameHeight = h
        emuRotation = info.rotation
        latestSeq = info.seq
        if w > 0 && h > 0 {
            if info.rotation == 0 || info.rotation == 2 {
                naturalWidth = w
                naturalHeight = h
            } else {
                naturalWidth = min(w, h)
                naturalHeight = max(w, h)
            }
        }
        let isLandscape = w > h
        let orientChanged = (lastIsLandscape != isLandscape)
        if orientChanged {
            lastIsLandscape = isLandscape
        }
        stateLock.unlock()

        DispatchQueue.main.async { [weak self] in
            if orientChanged {
                self?.onOrientationChanged?(isLandscape)
            }
            self?.needsDisplay = true
        }
    }

    private func ensureTexture(width: Int, height: Int) {
        guard let dev = self.device, width > 0, height > 0 else { return }
        if let tex = frameTexture, tex.width == width, tex.height == height {
            return
        }

        let bpr = width * 4
        let align = dev.minimumLinearTextureAlignment(for: .rgba8Unorm)
        if let buf = sharedBuffer, bpr % align == 0, bpr * height <= buf.length {
            let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            td.usage = [.shaderRead]
            td.storageMode = .shared
            if let zc = buf.makeTexture(descriptor: td, offset: 0, bytesPerRow: bpr) {
                self.frameTexture = zc
                self.zeroCopyActive = true
                return
            }
        }

        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        td.usage = [.shaderRead]
        td.storageMode = .shared
        self.frameTexture = dev.makeTexture(descriptor: td)
        self.zeroCopyActive = false
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsDisplay = true
    }

    func draw(in view: MTKView) {
        stateLock.lock()
        let w = frameWidth
        let h = frameHeight
        let seq = latestSeq
        stateLock.unlock()

        guard w > 0, h > 0,
              let drawable = currentDrawable,
              let rpd = currentRenderPassDescriptor else {
            return
        }

        ensureTexture(width: w, height: h)
        guard let tex = frameTexture else { return }

        if !zeroCopyActive, let client = emuClient, let ptr = emu_client_get_mmap_ptr(client) {
            tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: ptr, bytesPerRow: w * 4)
        }

        let viewW = max(Float(drawableSize.width), 1.0)
        let viewH = max(Float(drawableSize.height), 1.0)
        let texAspect = Float(w) / Float(h)
        let viewAspect = viewW / viewH
        let scale: SIMD2<Float>
        if texAspect > viewAspect {
            scale = SIMD2<Float>(1.0, viewAspect / texAspect)
        } else {
            scale = SIMD2<Float>(texAspect / viewAspect, 1.0)
        }
        lastScale = scale

        var uniforms = Uniforms(scale: scale, flipY: flipY ? 1 : 0)

        guard let cmdBuf = commandQueue.makeCommandBuffer(),
              let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }
        enc.setRenderPipelineState(pipelineState)
        enc.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setFragmentTexture(tex, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()

        if seq != drawnSeq {
            drawnSeq = seq
            fpsFrameCount += 1
            let now = CACurrentMediaTime()
            let dt = now - fpsLastTime
            if dt >= 1.0 {
                let fps = Double(fpsFrameCount) / dt
                fpsFrameCount = 0
                fpsLastTime = now
                onStatsUpdate?(w, h, fps, zeroCopyActive)
            }
        }
    }

    // ---------- Mouse -> Multi-Touch Input ----------

    override var acceptsFirstResponder: Bool { true }

    private func sendMouseTouch(_ event: NSEvent, pressure: Int32) {
        guard let client = emuClient else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let bw = max(Float(bounds.width), 1.0)
        let bh = max(Float(bounds.height), 1.0)

        // Convert AppKit bottom-left point into NDC [-1, 1] then remove aspect-fit scale
        let ndcX = (Float(pt.x) / bw) * 2.0 - 1.0
        let ndcY = (Float(pt.y) / bh) * 2.0 - 1.0
        let sx = max(lastScale.x, 0.001)
        let sy = max(lastScale.y, 0.001)

        // Visual UV in [0, 1] with (0,0) = top-left of Android screen
        let u = min(max((ndcX / sx + 1.0) * 0.5, 0.0), 1.0)
        let v = min(max((1.0 - (ndcY / sy + 1.0) * 0.5), 0.0), 1.0)

        stateLock.lock()
        let rot = emuRotation
        let natW = Float(naturalWidth)
        let natH = Float(naturalHeight)
        stateLock.unlock()

        // Transform visual (u, v) into panel natural (unrotated portrait) coordinates
        let tx: Float
        let ty: Float
        switch rot {
        case 1: // LANDSCAPE (90 deg CCW)
            tx = (1.0 - v) * natW
            ty = u * natH
        case 2: // REVERSE_PORTRAIT (180 deg)
            tx = (1.0 - u) * natW
            ty = (1.0 - v) * natH
        case 3: // REVERSE_LANDSCAPE (270 deg CCW / 90 deg CW)
            tx = v * natW
            ty = (1.0 - u) * natH
        default: // PORTRAIT (0 deg)
            tx = u * natW
            ty = v * natH
        }

        emu_client_send_touch(client, Int32(tx), Int32(ty), 0, pressure)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        isMouseDown = true
        sendMouseTouch(event, pressure: 512)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isMouseDown else { return }
        sendMouseTouch(event, pressure: 512)
    }

    override func mouseUp(with event: NSEvent) {
        guard isMouseDown else { return }
        isMouseDown = false
        sendMouseTouch(event, pressure: 0)
    }

    func sendKey(_ name: String) {
        guard let client = emuClient else { return }
        emu_client_send_key(client, name)
    }

    func toggleRotation() {
        guard let client = emuClient else { return }
        manualLandscape.toggle()
        emu_client_set_rotation(client, manualLandscape ? -90.0 : 0.0)
    }

    override func keyDown(with event: NSEvent) {
        guard let client = emuClient else { return }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 { // Escape -> Back
            sendKey("GoBack")
            return
        }
        if mods.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "h":
                sendKey("GoHome")
                return
            case "r":
                sendKey("AppSwitch")
                return
            case "l":
                toggleRotation()
                return
            case "v":
                flipY.toggle()
                return
            case "q":
                NSApp.terminate(nil)
                return
            default:
                break
            }
            if event.keyCode == 126 { // Cmd+Up
                sendKey("AudioVolumeUp")
                return
            }
            if event.keyCode == 125 { // Cmd+Down
                sendKey("AudioVolumeDown")
                return
            }
        }

        if let chars = event.characters, !chars.isEmpty {
            if event.keyCode == 51 { // Backspace
                sendKey("Backspace")
            } else if event.keyCode == 36 { // Return
                sendKey("Enter")
            } else {
                chars.withCString { emu_client_send_text(client, $0) }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private var metalView: MetalEmulatorView!
    private var client: OpaquePointer?

    let host: String
    let port: Int32
    let mmapPath: String

    init(host: String, port: Int32, mmapPath: String) {
        self.host = host
        self.port = port
        self.mmapPath = mmapPath
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let device = MTLCreateSystemDefaultDevice() else {
            fputs("Error: Metal device unavailable\n", stderr)
            NSApp.terminate(nil)
            return
        }

        let initialRect = NSRect(x: 120, y: 80, width: 450, height: 1000)
        window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "GakuMas M6 Metal UI | Connecting 127.0.0.1:\(port)..."
        window.backgroundColor = NSColor(calibratedWhite: 0.05, alpha: 1.0)
        window.delegate = self

        metalView = MetalEmulatorView(frame: initialRect, device: device)
        metalView.autoresizingMask = [.width, .height]
        metalView.onStatsUpdate = { [weak self] w, h, fps, zeroCopy in
            let mode = zeroCopy ? "0-copy MMAP" : "shared"
            self?.window.title = String(
                format: "M6 Metal UI | %dx%d | %.1f fps | %@ | Cmd+L:Rotate  Esc:Back  Cmd+H:Home",
                w, h, fps, mode
            )
        }
        metalView.onOrientationChanged = { [weak self] isLandscape in
            guard let win = self?.window, !win.styleMask.contains(.fullScreen) else { return }
            let targetSize = isLandscape ? NSSize(width: 1120, height: 504) : NSSize(width: 450, height: 1000)
            let oldFrame = win.frame
            let newFrame = win.frameRect(forContentRect: NSRect(origin: .zero, size: targetSize))
            let cx = oldFrame.midX
            let cy = oldFrame.midY
            let origin = NSPoint(x: max(20, cx - newFrame.width / 2), y: max(40, cy - newFrame.height / 2))
            win.setFrame(NSRect(origin: origin, size: newFrame.size), display: true, animate: true)
        }
        window.contentView = metalView

        let mmapSize = 64 * 1024 * 1024 // 64 MB page-aligned shared framebuffer (plenty for 4K RGBA8888)
        let selfPtr = Unmanaged.passUnretained(metalView).toOpaque()
        let cb: EmuFrameCallback = { infoPtr, userData in
            guard let infoPtr = infoPtr, let userData = userData else { return }
            let view = Unmanaged<MetalEmulatorView>.fromOpaque(userData).takeUnretainedValue()
            view.handleIncomingFrame(infoPtr.pointee)
        }

        client = host.withCString { hPtr in
            mmapPath.withCString { mPtr in
                emu_client_create(hPtr, port, mPtr, mmapSize, cb, selfPtr)
            }
        }
        if let c = client, let ptr = emu_client_get_mmap_ptr(c) {
            metalView.emuClient = c
            metalView.attachSharedMemory(ptr: ptr, size: emu_client_get_mmap_size(c))
        }

        window.makeKeyAndOrderFront(nil)
        setupMenuBar()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setupMenuBar() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "GakuMas M6 を終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let ctrlMenuItem = NSMenuItem()
        let ctrlMenu = NSMenu(title: "操作")
        let rotItem = NSMenuItem(title: "横 / 縦 回転", action: #selector(menuRotate), keyEquivalent: "l")
        rotItem.target = self
        ctrlMenu.addItem(rotItem)

        let homeItem = NSMenuItem(title: "ホーム", action: #selector(menuHome), keyEquivalent: "h")
        homeItem.target = self
        ctrlMenu.addItem(homeItem)

        let recentsItem = NSMenuItem(title: "アプリ履歴", action: #selector(menuRecents), keyEquivalent: "r")
        recentsItem.target = self
        ctrlMenu.addItem(recentsItem)

        let backItem = NSMenuItem(title: "戻る", action: #selector(menuBack), keyEquivalent: "\u{1b}")
        backItem.keyEquivalentModifierMask = []
        backItem.target = self
        ctrlMenu.addItem(backItem)

        ctrlMenu.addItem(.separator())

        let flipItem = NSMenuItem(title: "上下反転トグル", action: #selector(menuFlip), keyEquivalent: "v")
        flipItem.target = self
        ctrlMenu.addItem(flipItem)

        ctrlMenuItem.submenu = ctrlMenu
        mainMenu.addItem(ctrlMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuRotate() { metalView.toggleRotation() }
    @objc private func menuHome() { metalView.sendKey("GoHome") }
    @objc private func menuRecents() { metalView.sendKey("AppSwitch") }
    @objc private func menuBack() { metalView.sendKey("GoBack") }
    @objc private func menuFlip() { metalView.flipY.toggle() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let c = client {
            emu_client_destroy(c)
            client = nil
        }
    }
}

// ---------- Entry point ----------

var host = "127.0.0.1"
var port: Int32 = 8554
var mmapPath = "/tmp/gakumas_m6_fb.mmap"

var i = 1
let args = CommandLine.arguments
while i < args.count {
    switch args[i] {
    case "--host":
        if i + 1 < args.count { host = args[i + 1]; i += 1 }
    case "--port":
        if i + 1 < args.count, let p = Int32(args[i + 1]) { port = p; i += 1 }
    case "--mmap":
        if i + 1 < args.count { mmapPath = args[i + 1]; i += 1 }
    default:
        break
    }
    i += 1
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate(host: host, port: port, mmapPath: mmapPath)
app.delegate = delegate
app.run()
