import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var actor = 0
    @State private var action = ActionKind.skill
    @State private var power = 1
    @State private var showingShare = false

    var body: some View {
        NavigationStack {
            Form {
                Section("实时字幕") {
                    PiPPreview(controller: model.pip)
                        .frame(maxWidth: .infinity)
                        .frame(height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text(model.display.current).font(.headline)
                    Label(model.captureStatus, systemImage: "record.circle")
                        .foregroundStyle(model.captureStatus == "实时识别中" ? .green : .secondary)
                    Button(model.isRunning ? "重新开始轴并更新画中画" : "开始轴并显示画中画") {
                        model.startAxis()
                    }
                    Button("选择全屏录屏") { model.presentCapture() }
                        .disabled(!model.isRunning)
                    Button("关闭轴、录屏和画中画", role: .destructive) {
                        Task { await model.stop() }
                    }
                    .disabled(!model.isRunning && model.captureStatus == "未录屏")
                }

                Section("四人简称") {
                    ForEach(0..<4, id: \.self) { index in
                        TextField("槽位 \(index + 1)", text: Binding(
                            get: { model.names[index] },
                            set: { model.updateName($0, at: index) }
                        ))
                    }
                }
                .disabled(model.isRunning)

                Section("当前轴") {
                    ForEach(model.steps) { step in
                        Text(step.label(names: model.displayNames))
                    }
                    .onDelete(perform: model.delete)
                    .onMove(perform: model.move)
                    if model.steps.isEmpty {
                        Text("请添加至少一个步骤").foregroundStyle(.secondary)
                    }
                }
                .disabled(model.isRunning)

                Section("添加步骤") {
                    Picker("角色", selection: $actor) {
                        ForEach(0..<4, id: \.self) { Text(model.displayNames[$0]).tag($0) }
                    }
                    Picker("动作", selection: $action) {
                        ForEach([ActionKind.skill, .link, .ultimate]) { Text($0.label).tag($0) }
                    }
                    Button("添加动作") { model.addAction(action, slot: actor) }
                    Picker("技力条件", selection: $power) {
                        ForEach(1...3, id: \.self) { Text("需 \($0) 格技力").tag($0) }
                    }
                    Button("添加技力条件") { model.addPower(power) }
                }
                .disabled(model.isRunning)

                Section {
                    Button("离线完整轴分享码") { showingShare = true }
                        .disabled(model.isRunning)
                }

                Section("使用顺序") {
                    Text("1. 开始轴并允许系统画中画。\n2. 在系统选择器中选择整个屏幕。\n3. 返回游戏；把字幕放在不遮挡 HUD 的位置。\n4. 通过本页或系统录屏指示结束。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("验证边界") {
                    Text("iOS 27＋真机。当前仅移植已验证的样本 HUD 与槽位 1 识别参数；其他角色槽位和不同布局需要重新标定。只分析本地像素，不保存录像、不采集音频、不联网，不读写游戏数据或生成触控。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Endaxis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { EditButton().disabled(model.isRunning) }
            .sheet(isPresented: $showingShare) { ShareSheet(model: model) }
            .alert("提示", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("好") { model.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }
}

private struct ShareSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var status = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TextEditor(text: $code)
                    .font(.system(.caption, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .border(.quaternary)
                HStack {
                    Button("重新生成") { code = model.exportCode() }
                    Button("复制") {
                        UIPasteboard.general.string = code
                        status = "已复制"
                    }
                    Spacer()
                    Button("导入并覆盖") {
                        model.errorMessage = nil
                        model.importCode(code)
                        if model.errorMessage == nil { dismiss() }
                        else { status = model.errorMessage ?? ""; model.errorMessage = nil }
                    }
                }
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            .padding()
            .navigationTitle("分享码")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .onAppear { if code.isEmpty { code = model.exportCode() } }
        }
    }
}
