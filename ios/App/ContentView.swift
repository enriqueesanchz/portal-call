import Call
import CoreImage.CIFilterBuiltins
import SwiftUI

struct ContentView: View {
    @ObservedObject var calls: Calls

    var body: some View {
        VStack(spacing: 20) {
            switch calls.phase {
            case .home: home
            case .waiting: waiting
            case .call: call
            }
        }
        .multilineTextAlignment(.center)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .padding(24)
        .frame(maxWidth: 480, maxHeight: .infinity)
    }

    @ViewBuilder private var home: some View {
        Text("portal-call").font(.largeTitle.bold())
        Text("Calls go directly between the two of you, encrypted, with no server in between.")
            .foregroundStyle(.secondary)
        Button("New call") { calls.start() }.buttonStyle(.borderedProminent)
        TextField("Paste a ticket", text: $calls.typed)
            .textFieldStyle(.roundedBorder)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit { calls.join() }
        Button("Join") { calls.join() }
        Text(calls.error).foregroundStyle(.red)
    }

    @ViewBuilder private var waiting: some View {
        if let ticket = calls.ticket {
            if let code = qr(CallScheme + ticket) {
                Image(uiImage: code).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth: 280)
                    .accessibilityLabel("QR code with the ticket")
            }
            Text("Let the other person scan this, or send them the link. It works once, for 15 minutes.")
            ShareLink("Send link", item: CallLink + ticket)
        }
        Text(calls.progress).foregroundStyle(.secondary)
        Button("Cancel") { calls.hangUp() }
    }

    @ViewBuilder private var call: some View {
        Spacer()
        Text(note).font(.title2)
        Spacer()
        Button(calls.mic ? "Mic on" : "Mic off", systemImage: calls.mic ? "mic.fill" : "mic.slash.fill") {
            calls.toggleMic()
        }
        Button("Hang up", systemImage: "phone.down.fill", role: .destructive) { calls.hangUp() }
            .buttonStyle(.borderedProminent)
    }

    private var note: String {
        switch calls.connection {
        case .connected: return calls.peerMic ? "In a call" : "Their mic is off"
        case .disconnected, .failed: return "Bad connection…"
        default: return "Connecting…"
        }
    }

    private func qr(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        // White around it: scanners need the margin on a dark screen.
        guard let code = filter.outputImage,
              let image = CIContext().createCGImage(
                code.composited(over: CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -3, dy: -3))),
                from: code.extent.insetBy(dx: -3, dy: -3))
        else { return nil }
        return UIImage(cgImage: image)
    }
}
