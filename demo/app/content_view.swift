import SwiftUI
import UIKit
import Combine
import Darwin

private func sysctlValue(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return "?" }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "?" }
    let bytes = buffer.prefix { $0 != 0 }
    return String(bytes: bytes, encoding: .utf8) ?? "?"
}

struct ContentView: View {
    private enum Phase: Int {
        case idle = 0
        case kaslr = 1
        case exploit = 2
        case find = 3
        case remote = 4        // remotecall'ing... (1/3)
        case done = 5
        case failed = 6
        case remote2 = 7       // remotecall'ing... (2/3)
        case remote3 = 8       // remotecall'ing... (3/3)
    }

    private struct Step: Identifiable {
        let id: Int
        let title: String
        let detail: String
        let symbol: String
    }

    private let steps: [Step] = [
        Step(id: 0, title: "KASLR", detail: "LZFSE 泄露 · slide 解析", symbol: "lock.open.fill"),
        Step(id: 1, title: "Kernel R/W", detail: "ANE 载体 · 读写原语", symbol: "cpu"),
        Step(id: 2, title: "SpringBoard", detail: "PID 37 · 线程定位", symbol: "magnifyingglass"),
        Step(id: 3, title: "RemoteCall", detail: "3 次远程调用", symbol: "arrow.left.arrow.right.circle.fill"),
        Step(id: 4, title: "Overlay", detail: "覆盖层注入 SpringBoard", symbol: "photo.fill.on.rectangle.fill"),
    ]

    @State private var phase: Phase = .idle
    @State private var logLines: [String] = []
    @State private var showLog = true
    @AppStorage("overlay_animation") private var overlayAnimated = true

    private let logTimer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    // MARK: derived state

    private var isRunning: Bool {
        switch phase {
        case .kaslr, .exploit, .find, .remote, .remote2, .remote3: return true
        default: return false
        }
    }

    private var isEnabled: Bool {
        phase == .idle || phase == .done || phase == .failed
    }

    private var finishedCount: Int {
        switch phase {
        case .idle: return 0
        case .kaslr: return 0
        case .exploit: return 1
        case .find: return 2
        case .remote, .remote2, .remote3: return 3
        case .done: return steps.count
        case .failed: return 0
        }
    }

    private var activeIndex: Int? {
        switch phase {
        case .kaslr: return 0
        case .exploit: return 1
        case .find: return 2
        case .remote, .remote2, .remote3: return 3
        default: return nil
        }
    }

    private var progress: Double {
        Double(finishedCount) / Double(steps.count)
    }

    private var statusTitle: String {
        switch phase {
        case .idle: return "准备就绪"
        case .kaslr: return "解析 KASLR…"
        case .exploit: return "初始化内核读写…"
        case .find: return "定位 SpringBoard…"
        case .remote: return "RemoteCall 1/3"
        case .remote2: return "RemoteCall 2/3"
        case .remote3: return "RemoteCall 3/3"
        case .done: return "完成 · 覆盖层已注入"
        case .failed: return "失败 — 重启后重试"
        }
    }

    private var statusColor: Color {
        switch phase {
        case .done: return .green
        case .failed: return .red
        case .idle: return .white
        default: return .cyan
        }
    }

    private var buttonTitle: String {
        switch phase {
        case .idle: return "开始 RUN"
        case .done: return "已完成"
        case .failed: return "重试"
        default: return statusTitle
        }
    }

    private let backgroundGradient = LinearGradient(
        colors: [Color(red: 0.04, green: 0.06, blue: 0.12),
                 Color(red: 0.07, green: 0.05, blue: 0.14)],
        startPoint: .top, endPoint: .bottom)

    var body: some View {
        ZStack {
            backgroundGradient.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerCard
                    statusCard
                    stepsCard
                    animationCard
                    if showLog { logCard }
                    runButton
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
        }
        .navigationTitle("Terminus Demo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color(red: 0.04, green: 0.06, blue: 0.12), for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .preferredColorScheme(.dark)
        .onAppear {
            if CommandLine.arguments.contains("--no-animation") {
                overlayAnimated = false
            }
            KRWDuoSetOverlayAnimated(overlayAnimated)
            refreshLog()
            if CommandLine.arguments.contains("--auto-run") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    run()
                }
            }
        }
        .onReceive(logTimer) { _ in
            refreshLog()
        }
    }

    // MARK: cards

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.cyan)
                    .frame(width: 40, height: 40)
                    .background(Color.cyan.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Terminus Demo")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    Text("ANE kernel R/W → SpringBoard RemoteCall")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
            }
            Divider().overlay(Color.white.opacity(0.08))
            HStack(spacing: 18) {
                infoChip("设备", sysctlValue("hw.machine"))
                infoChip("系统", sysctlValue("kern.osversion"))
                infoChip("内核", "XNU")
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private func infoChip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.9))
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle()
                    .fill(statusColor.opacity(0.85))
                    .frame(width: 9, height: 9)
                Text(statusTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(statusColor)
                Spacer()
                Text(String(format: "%d%%", Int(progress * 100)))
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.7))
            }
            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(phase == .failed ? .red : .cyan)
            if isRunning {
                Text("保持前台与亮屏，过程约 2–3 分钟")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var stepsCard: some View {
        VStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepRow(index: index, step: step)
                if index < steps.count - 1 {
                    Rectangle()
                        .fill(Color.white.opacity(0.06))
                        .frame(height: 1)
                        .padding(.leading, 48)
                }
            }
        }
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private func stepRow(index: Int, step: Step) -> some View {
        let done = phase == .done || index < finishedCount
        let active = activeIndex == index
        let failed = phase == .failed && activeIndex == nil && index == finishedCount

        let tint: Color = {
            if done { return .green }
            if active { return .cyan }
            if failed { return .red }
            return .white.opacity(0.3)
        }()

        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(tint.opacity(active ? 0.18 : 0.10))
                    .frame(width: 34, height: 34)
                if done {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.green)
                } else {
                    Image(systemName: step.symbol)
                        .font(.system(size: 14))
                        .foregroundStyle(tint)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(done || active ? .white : .white.opacity(0.5))
                Text(step.detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.4))
            }
            Spacer()
            if active {
                ProgressView().scaleEffect(0.7).tint(.cyan)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var animationCard: some View {
        HStack(spacing: 12) {
            Image(systemName: overlayAnimated ? "wand.and.stars" : "photo")
                .font(.system(size: 16))
                .foregroundStyle(.cyan)
                .frame(width: 32, height: 32)
                .background(Color.cyan.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("覆盖层动画")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text(overlayAnimated ? "图片在 SpringBoard 上漂移" : "仅显示静态图片")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            }
            Spacer()
            Toggle("", isOn: $overlayAnimated)
                .labelsHidden()
                .tint(.cyan)
                .disabled(isRunning)
        }
        .padding(14)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.cyan)
                Text("实时日志")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text("\(logLines.count) 行")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.4))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if logLines.isEmpty {
                            Text("等待日志…")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.35))
                        }
                        ForEach(Array(logLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(colorFor(line))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Color.clear.frame(height: 1).id("log-bottom")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 190)
                .onChange(of: logLines.count) { _ in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("log-bottom", anchor: .bottom)
                    }
                }
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    private func colorFor(_ line: String) -> Color {
        if line.contains("FAIL") || line.contains("failed") || line.contains("error") {
            return Color(red: 1.0, green: 0.42, blue: 0.42)
        }
        if line.contains("PASS") || line.contains("PASS") { return .green.opacity(0.9) }
        if line.contains("OVERLAY") || line.contains("overlay") { return .yellow.opacity(0.9) }
        return .white.opacity(0.75)
    }

    private var runButton: some View {
        Button(action: run) {
            HStack(spacing: 8) {
                if isRunning {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: phase == .done ? "checkmark.seal.fill" : "play.fill")
                }
                Text(buttonTitle)
                    .font(.system(size: 16, weight: .bold))
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                LinearGradient(colors: phase == .failed ? [.red, .pink] : [.cyan, .blue],
                               startPoint: .leading, endPoint: .trailing))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .cyan.opacity(isEnabled ? 0.35 : 0), radius: 12, y: 4)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.75)
    }

    // MARK: actions

    private func refreshLog() {
        let path = NSHomeDirectory() + "/Documents/Demo.log"
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n").map { raw -> String in
            let s = String(raw)
            if let r = s.range(of: "] ") { return String(s[r.upperBound...]) }
            return s
        }
        let tail = Array(lines.suffix(160))
        if tail != logLines { logLines = tail }
    }

    private func run() {
        guard isEnabled else { return }
        KRWDuoSetOverlayAnimated(overlayAnimated)
        phase = .kaslr
        // Long exploit phases: keep the display from sleeping mid-run.
        UIApplication.shared.isIdleTimerDisabled = true
        RemoteCallRun { newPhase in
            DispatchQueue.main.async {
                if let mapped = Phase(rawValue: Int(newPhase.rawValue)) {
                    phase = mapped
                    refreshLog()
                    if mapped == .failed {
                        UIApplication.shared.isIdleTimerDisabled = false
                    } else if mapped == .done {
                        // Drop to the Home Screen so the SpringBoard overlay
                        // is what remains on screen, then exit the app.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            UIApplication.shared.perform(
                                NSSelectorFromString("suspend"))
                            DispatchQueue.main.asyncAfter(
                                deadline: .now() + 0.5) {
                                exit(0)
                            }
                        }
                    }
                }
            }
        }
    }
}
