import BrowserInterop
import CovalentRPC
import ElementaryFlow
import ElementaryUI
import Serialization
import Shared

@View
struct ContentView {
    let live: any Live

    var body: some View {
        FlexColumn {
            Block(maxWidth: 600) {
                FlexColumn(gap: 36) {
                    IntroView()
                    CountdownView(live: live)
                    ClicksView(live: live)
                }
            }
            .style(.width(.percent(100)), .margin(x: .auto))
        }
        .style(
            .position(.fixed),
            .inset(0),
            .overflow(.auto),
            .padding(t: 56, r: 16, b: 48, l: 16),
            .background(.graphPaper),
            .color(.ink),
            .fontFamily(.body)
        )
    }
}

/// A stream that ends: the server counts down, the page follows along.
@View
private struct CountdownView {
    let live: any Live
    let start = 10

    @State var value: Int?
    @State var note = "Not started."
    @State var task: Task<Void, Never>?

    var body: some View {
        Block {
            CardHeader(title: "Countdown", chip: task == nil ? "idle" : "streaming", chipFill: task == nil ? .paper : .lime)
            Paragraph {
                Code(text: "for try await n in try await live.countdown(from: \(start))")
            }
            .style(.margin(0))

            Heading(value.map { "\($0)" } ?? "–", tag: HTMLTag.h2.self)
                .style(
                    .margin(t: 20, b: 12),
                    .textAlign(.center),
                    .fontFamily(.display),
                    .fontSize("clamp(3rem, 14vw, 5rem)"),
                    .fontWeight(.normal),
                    .lineHeight("1")
                )

            Block {
                Block {}
                    .style(
                        .width(.percent(Double(progress))),
                        .height(.percent(100)),
                        .background(.pink)
                    )
            }
            .style(.height(18), .borderWidth(3), .borderStyle("solid"), .borderColor(.ink), .background(.paper))

            Paragraph(note)
                .style(.margin(t: 12, b: 0), .textAlign(.center), .fontFamily(.mono), .fontSize(.rem(0.8)))

            FlexRow(justify: .center, gap: 14, wrap: .wrap) {
                ChunkyButton(title: "Start", fill: .gold, enabled: task == nil) { begin() }
                ChunkyButton(title: "Stop", fill: .paper, enabled: task != nil) { task?.cancel() }
            }
            .style(.margin(t: 20))
        }
        .style(contentsOf: .card)
    }

    private var progress: Int {
        guard let value else { return 0 }
        return (start - value) * 100 / start
    }

    private func begin() {
        task = Task {
            note = "Streaming…"
            do {
                for try await number in try await live.countdown(from: start) { value = number }
                note = "Done. The server ended the stream."
            } catch let error as RPCError {
                note = error.message
            } catch {
                note = "The call failed."
            }
            task = nil
        }
    }
}

/// A stream that doesn't end: every click, from every open page, as it happens.
@View
private struct ClicksView {
    let live: any Live

    @State var clicks: Int?
    @State var isListening = false

    var body: some View {
        Block {
            CardHeader(title: "Live clicks", chip: isListening ? "live" : "reconnecting", chipFill: isListening ? .lime : .pink)
            Paragraph {
                Code(text: "for try await count in try await live.clicks()")
            }
            .style(.margin(0))

            Heading(clicks.map { "\($0)" } ?? "–", tag: HTMLTag.h2.self)
                .style(
                    .margin(t: 20, b: 6),
                    .textAlign(.center),
                    .fontFamily(.display),
                    .fontSize("clamp(3rem, 14vw, 5rem)"),
                    .fontWeight(.normal),
                    .lineHeight("1")
                )
            Paragraph("Open this page in a second tab and click there.")
                .style(.margin(0), .textAlign(.center), .fontFamily(.mono), .fontSize(.rem(0.8)))

            FlexRow(justify: .center) {
                ChunkyButton(title: "Click", fill: .pink, enabled: true) { click() }
            }
            .style(.margin(t: 20))
        }
        .style(contentsOf: .card)
        .task { await listen() }
    }

    /// Listens for as long as the page is open. A stream doesn't resume after a dropped
    /// connection, so a new call starts over, with the current count first.
    private func listen() async {
        while !Task.isCancelled {
            do {
                let stream = try await live.clicks()
                isListening = true
                for try await count in stream {
                    clicks = count
                }
            } catch {}
            isListening = false
            await delay(milliseconds: 2000)
        }
    }

    private func click() {
        Task { try? await live.click() }
    }
}

/// `Task.sleep` isn't available in Embedded Swift, so this waits on the browser's timer.
private func delay(milliseconds: Double) async {
    await withCheckedContinuation { continuation in
        do {
            try setTimeout({ continuation.resume() }, milliseconds)
        } catch {
            continuation.resume()
        }
    }
}

@View
private struct IntroView {
    var body: some View {
        FlexColumn(align: .start) {
            Heading("Live streams")
                .style(
                    .margin(b: 14),
                    .fontFamily(.display),
                    .fontSize("clamp(2.6rem, 11vw, 4.75rem)"),
                    .fontWeight(.normal),
                    .lineHeight("0.9"),
                    .letterSpacing(.em(-0.02)),
                    .textTransform("uppercase"),
                    .textShadow("4px 4px 0 \(CSSColor.pink.rawValue)")
                )
            Paragraph {
                "Distributed methods that return an "
                Code(text: "RPCStream")
                ". The server sends values as JSON Lines as they come, and this Embedded Swift page reads them with "
                Code(text: "fetch")
                "."
            }
            .style(.margin(0), .maxWidth(560), .fontSize(.rem(1.05)), .lineHeight("1.5"))
        }
    }
}

@View
private struct CardHeader {
    var title: String
    var chip: String
    var chipFill: CSSColor

    var body: some View {
        FlexRow(justify: .spaceBetween, align: .center, gap: 8, wrap: .wrap) {
            Heading(title, tag: HTMLTag.h3.self)
                .style(.margin(0), .fontFamily(.display), .fontWeight(.normal), .textTransform("uppercase"))
            Chip(text: chip, fill: chipFill)
        }
        .style(.margin(b: 16))
    }
}

@View
private struct Code {
    var text: String

    var body: some View {
        code { text }
            .style(
                .padding(y: 1, x: 5),
                .background(.canvas),
                .borderWidth(2),
                .borderStyle("solid"),
                .borderColor(.ink),
                .fontFamily(.mono),
                .fontSize(.em(0.82))
            )
    }
}

@View
private struct Chip {
    var text: String
    var fill: CSSColor

    var body: some View {
        Paragraph(text)
            .style(
                .margin(0),
                .padding(y: 4, x: 10),
                .background(fill),
                .borderWidth(2),
                .borderStyle("solid"),
                .borderColor(.ink),
                .fontFamily(.mono),
                .fontSize(.rem(0.75)),
                .fontWeight(.bold),
                .letterSpacing(.em(0.04)),
                .textTransform("uppercase"),
                .whiteSpace("nowrap")
            )
    }
}

@View
private struct ChunkyButton {
    var title: String
    var fill: CSSColor
    var enabled: Bool
    var action: () -> Void

    var body: some View {
        button(.type(.button)) { title }
            .attributes(.disabled, when: !enabled)
            .onClick { action() }
            .style(
                .padding(y: 12, x: 20),
                .minHeight(48),
                .borderWidth(3),
                .borderStyle("solid"),
                .borderColor(.ink),
                .borderRadius(0),
                .background(fill),
                .color(.ink),
                .fontFamily(.display),
                .fontSize(.rem(0.95)),
                .fontWeight(.normal),
                .letterSpacing(.em(0.03)),
                .textTransform("uppercase"),
                .cursor(.pointer),
                .boxShadow(.hard(5)),
                .releaseTransition
            )
            .style(when: .hover, .transform(.translate(-1, -1)), .boxShadow(.hard(6)))
            .style(when: .active, .transform(.translate(3, 3)), .boxShadow(.hard(2)), .pressTransition)
            .style(when: .disabled, .transform("none"), .boxShadow(.hard(5)), .opacity(0.35), .cursor(.default), .disableTransition)
    }
}
