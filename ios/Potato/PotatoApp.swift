import SwiftUI

@main
struct PotatoApp: App {
    @State private var talk = Talk.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(talk: talk)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: talk.activate()
            case .background: talk.deactivate()
            default: break
            }
        }
    }
}

struct ContentView: View {
    let talk: Talk

    var body: some View {
        if talk.phase == .pairing {
            ZStack(alignment: .bottom) {
                Scanner { talk.pair($0) }
                    .ignoresSafeArea()
                Text("On your Mac, enter your relay in **Setup → Extras**, then choose **Pair iPhone…** and scan the code.")
                    .multilineTextAlignment(.center)
                    .padding()
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
                    .padding()
            }
        } else {
            Orb(talk: talk)
                .frame(width: 400, height: 400)
                .frame(width: 320, height: 320)
                .contentShape(.circle)
                .onTapGesture(perform: talk.toggle)
                .accessibilityElement()
                .accessibilityLabel(talk.phase == .listening ? "Stop listening" : "Start listening")
                .accessibilityAddTraits(.isButton)
                // Hung below the ring rather than stacked with it, so text never moves the ring.
                .overlay(alignment: .bottom) {
                    VStack(spacing: 6) {
                        Text(prompt)
                            .font(.headline)
                            .contentTransition(.opacity)
                        Text(talk.note)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .opacity(talk.note.isEmpty || talk.question != nil ? 0 : 1)
                    }
                    .frame(width: 320)
                    .alignmentGuide(.bottom) { $0[.top] - 4 }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .ignoresSafeArea()
                .overlay(alignment: .top) {
                    HStack {
                        Circle()
                            .fill(talk.macOnline ? .green : .secondary)
                            .frame(width: 8, height: 8)
                        Text(talk.macOnline ? "Mac online" : "Mac offline")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            Button("Pair Again", role: .destructive) { talk.unpair() }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.title3)
                        }
                        .accessibilityLabel("More")
                    }
                    .padding(.horizontal)
                }
                .overlay(alignment: .bottom) {
                    // Kept to three short rows so it never reaches the text under the ring.
                    VStack(spacing: 12) {
                        if !talk.status.isEmpty {
                            Text(talk.question ?? talk.status)
                                .font(.callout)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity)
                                .contentTransition(.opacity)
                                .transition(.opacity)
                        }
                        if !talk.options.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(talk.options, id: \.self) { option in
                                        Button(option) { talk.answer(option) }
                                            .buttonStyle(.bordered)
                                    }
                                }
                                .padding(.horizontal)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .transition(.opacity)
                        }
                        HStack(spacing: 12) {
                            if talk.speaking {
                                Button("Cancel", role: .cancel) { talk.cancel() }
                                    .buttonStyle(.bordered)
                                    .transition(.opacity)
                            }
                            if talk.running {
                                Button("Stop Task", role: .destructive) { talk.stopTask() }
                                    .buttonStyle(.bordered)
                                    .transition(.opacity)
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
            .tint(Color(red: 0.22, green: 0.74, blue: 0.97))
            .animation(.easeInOut(duration: 0.25), value: prompt)
            .animation(.easeInOut(duration: 0.25), value: talk.note)
            .animation(.easeInOut(duration: 0.25), value: talk.status)
            .animation(.easeInOut(duration: 0.25), value: talk.options)
            .animation(.easeInOut(duration: 0.25), value: talk.speaking)
            .animation(.easeInOut(duration: 0.25), value: talk.running)
        }
    }

    private var prompt: String {
        switch talk.phase {
        case .listening: talk.speaking ? "Hearing you…" : talk.isWorking ? "Working… still listening" : "Listening"
        case .idle, .pairing: "Tap to listen"
        }
    }
}
