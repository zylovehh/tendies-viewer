//
//  PosterView.swift
//  mond
//
//  Created by ruter on 11.08.26.
//

import SwiftUI
import UniformTypeIdentifiers
import SafariServices

struct PosterView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var state: AppState
    
    @State private var show_settings: Bool = false
    @State private var show_importer: Bool = false
    @State private var show_explorer: Bool = false
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        apply()
                    } label: {
                        HStack {
                            if busy {
                                ProgressView()
                            }
                            
                            Text("应用壁纸")
                        }
                    }
                    .disabled(busy)

                    if false {
                        Button {
                            reset()
                        } label: {
                            Text("重置")
                        }
                        .disabled(state.poster_files.isEmpty || busy)
                    }
                }
                
                Section {
                    Button {
                        show_importer = true
                    } label: {
                        Text("导入壁纸包")
                    }
                    .disabled(busy)
                    
                    Button {
                        show_explorer = true
                    } label: {
                        Text("在线壁纸库")
                    }
                    .disabled(busy)
                } footer: {
                    Text("一次最多导入 5 个壁纸包。\n**注意：**一次导入超过 5 个不推荐，超过 15 个非常危险，别说没提醒你。")
                }

                if !state.poster_files.isEmpty {
                    Section {
                        ForEach(state.poster_files, id: \.self) { url in
                            Text(url.lastPathComponent)
                        }
                        .onDelete { offsets in
                            state.remove_poster_files(at: offsets)
                        }
                    } header: {
                        Label("已导入", systemImage: "document.on.document")
                    }
                }
            }
            .navigationTitle("壁纸（PosterBoard）")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack {
                        Button {
                            show_settings = true
                        } label: {
                            Image(systemName: "gear")
                        }
                    }
                }
            }
            .sheet(isPresented: $show_explorer) {
                TendiesView()
            }
            .fileImporter(isPresented: $show_importer, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                switch result {
                    case .success(let urls):
                        urls.forEach {
                            state.append_poster_file($0)
                        }
                    case .failure(let error):
                        print("(pb) 导入失败：\(error)")
                }
            }
        }
    }

    private func apply() {
        busy = true
        do {
            let count = try pb.apply(at: state.poster_files)
            print("(pb) 已应用 \(count) 个壁纸描述符")
            busy = false
            Alertinator.shared.alert(
                title: "壁纸应用成功！",
                body: "让壁纸生效：\n1. 点「打开」启动海报应用\n2. 在多任务界面把它划掉",
                actionLabel: "打开",
                action: {
                    // state.respring()
                    
                    let cls = objc_getClass("LSApplicationWorkspace") as? NSObject
                    let ws = cls?.perform(Selector(("defaultWorkspace"))).takeUnretainedValue()
                    _ = ws?.perform(Selector(("openApplicationWithBundleID:")), with: "com.apple.PosterBoard")
                }
            )
        } catch {
            print("(pb) 应用失败：\(error.localizedDescription)\n")
            busy = false
            Alertinator.shared.alert(
                title: "壁纸应用失败！",
                body: "重启 App 再试一次，详细原因看日志。"
            )
        }
    }

    private func reset() {
        busy = true
        do {
            try pb.reset()
            print("(pb) 重置完成")
            busy = false
            Alertinator.shared.alert(
                title: "已恢复原样！",
                body: "注销桌面后生效。",
                actionLabel: "注销桌面",
                action: {
                    state.respring()
                }
            )
        } catch {
            print("(pb) 失败：\(error.localizedDescription)")
            busy = false
            Alertinator.shared.alert(
                title: "恢复失败！",
                body: "重启 App 再试一次，详细原因看日志。"
            )
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
