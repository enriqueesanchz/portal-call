import Call
import CoreImage.CIFilterBuiltins
import SwiftUI

struct ContentView: View {
    @ObservedObject var calls: Calls

    var body: some View {
        if calls.phase == .call {
            CallView(calls: calls)
        } else {
            VStack(spacing: 20) {
                if calls.phase == .home { home } else { waiting }
            }
            .multilineTextAlignment(.center)
            .buttonStyle(.bordered)
            .controlSize(.large)
            .padding(24)
            .frame(maxWidth: 480, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var home: some View {
        Text("portal-call").font(.largeTitle.bold())
        Text("Calls go directly between the two of you, encrypted, with no server in between.")
            .foregroundStyle(.secondary)
        Button("New call") { calls.start() }.buttonStyle(.borderedProminent)
        Button("Scan a QR code") { calls.scan() }
            .sheet(isPresented: $calls.scanning) { scanner }
        TextField("or paste a ticket", text: $calls.typed)
            .textFieldStyle(.roundedBorder)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit { calls.join(calls.typed) }
        Button("Join") { calls.join(calls.typed) }
        Text(calls.error).foregroundStyle(.red)
    }

    private var scanner: some View {
        NavigationStack {
            Scanner { calls.scanned($0) }
                .ignoresSafeArea()
                .overlay(alignment: .bottom) {
                    Text("Scan the QR code on the other person's screen")
                        .padding(12).background(.black.opacity(0.6), in: Capsule()).padding()
                }
                .toolbar { Button("Cancel") { calls.scanning = false } }
        }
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
