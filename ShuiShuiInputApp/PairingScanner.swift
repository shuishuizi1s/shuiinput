import AVFoundation
import ShuiShuiLogic
import SwiftUI
import VisionKit

/// Runs only in the host app after the user taps the scan button.
struct PairingScanner: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var ready = false
    @State private var problem: String?
    @State private var invalid = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let problem {
                    ContentUnavailableView("相机暂不可用", systemImage: "camera.fill",
                                           description: Text(problem))
                } else if ready && scenePhase == .active {
                    CameraReader { payload in
                        guard ClipboardHub.shared.pairScannedCode(payload) else {
                            invalid = true
                            return false
                        }
                        dismiss()
                        return true
                    } unavailable: {
                        problem = "无法启动相机，请返回并手动输入配对码。"
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    Text(invalid ? "未能配对，请对准睡睡的配对二维码，或手动输入配对码。"
                                 : "对准自己 Mac 上的睡睡配对二维码，识别后会自动配对。")
                        .multilineTextAlignment(.center)
                        .foregroundStyle(invalid ? Color.orange : Color.secondary)
                } else {
                    Spacer()
                    ProgressView("正在准备相机…")
                    Spacer()
                }
                Button("手动输入配对码") { dismiss() }
            }
            .padding()
            .navigationTitle("扫码配对")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            guard DataScannerViewController.isSupported else {
                problem = "此设备不支持扫码，请使用配对码。"
                return
            }
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            guard allowed else {
                problem = "请在系统设置中允许睡睡使用相机，或手动输入配对码。"
                return
            }
            guard DataScannerViewController.isAvailable else {
                problem = "请检查相机是否被其他应用占用，或手动输入配对码。"
                return
            }
            problem = nil
            ready = true
        }
    }
}

private struct CameraReader: UIViewControllerRepresentable {
    let receive: (String) -> Bool
    let unavailable: () -> Void

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let reader: CameraReader
        var stopped = false
        init(_ reader: CameraReader) { self.reader = reader }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !stopped else { return }
            for case .barcode(let barcode) in addedItems {
                if let payload = barcode.payloadStringValue, reader.receive(payload) {
                    stopped = true
                    scanner.stopScanning()
                    break
                }
            }
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            guard !stopped else { return }
            stopped = true
            reader.unavailable()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        Task { @MainActor in
            guard !coordinator.stopped else { return }
            do { try scanner.startScanning() }
            catch { coordinator.reader.unavailable() }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.stopped = true
        scanner.delegate = nil
        scanner.stopScanning()
    }
}
