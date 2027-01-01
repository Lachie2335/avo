import SwiftUI
import AVFoundation
import VisionKit

struct PairScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let view = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                              recognizesMultipleItems: false, isHighlightingEnabled: true)
        view.delegate = context.coordinator
        Task { @MainActor in
            if await AVCaptureDevice.requestAccess(for: .video) {
                do { try view.startScanning() } catch { found("") }
            } else { found("") }
        }
        return view
    }
    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ view: DataScannerViewController, coordinator: Coordinator) { view.stopScanning() }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        var done = false
        init(_ found: @escaping (String) -> Void) { self.found = found }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if !done, case .barcode(let barcode) = item, let value = barcode.payloadStringValue,
                   value.hasPrefix("avo-remote:") {
                    done = true
                    dataScanner.stopScanning()
                    found(value)
                }
            }
        }
    }
}
