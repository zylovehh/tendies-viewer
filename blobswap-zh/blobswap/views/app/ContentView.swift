//
//  ContentView.swift
//  blobswap 汉化修复版
//
//  主界面。原版在没选载体文件夹时弹窗，再从弹窗里拉起 SwiftUI
//  fileImporter 选文件夹，部分系统上点「打开」没反应。这里改成
//  主界面直接放一个「选择载体文件夹」按钮，走系统选择器。
//

import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState

    @State private var show_settings = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LogView()
                        .modifier(TerminalPlatter())
                } header: {
                    Label("日志", systemImage: "apple.terminal")
                }

                if state.carrier_path == nil {
                    Section {
                        Button {
                            pick_carrier()
                        } label: {
                            Label("选择载体文件夹", systemImage: "folder.badge.plus")
                        }
                    } header: {
                        Label("载体文件夹", systemImage: "folder")
                    } footer: {
                        Text("还没选载体文件夹。点上面按钮，在「我的 iPhone」下面随便进一个文件夹，再点右上角「打开」。文件夹里的内容不会被读取。")
                    }
                } else if !state.valid {
                    Section {
                        Button {
                            state.issue_token()
                        } label: {
                            Label("获取令牌", systemImage: "lock.shield")
                        }

                        Button {
                            pick_carrier()
                        } label: {
                            Label("更换载体文件夹", systemImage: "folder")
                        }
                    } header: {
                        Label("载体文件夹", systemImage: "folder")
                    } footer: {
                        Text("载体：\(state.carrier_path ?? "")")
                    }
                }

                Section {
                    NavigationLink {
                        PosterView()
                    } label: {
                        Text("壁纸（PosterBoard）")
                    }

                    NavigationLink {
                        SantanderView("/private/var/mobile/Containers/Data/Application/")
                    } label: {
                        Text("应用数据（HouseArrest）")
                    }

                    NavigationLink {
                        SantanderView("/private/var/mobile/Containers/")
                    } label: {
                        Text("文件浏览")
                    }
                } header: {
                    Label("功能", systemImage: "paintbrush")
                }
                .disabled(state.path != "/private/var/mobile/Containers/" || !state.valid)
            }
            .navigationTitle("blob_swap")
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
            .sheet(isPresented: $show_settings) {
                SettingsView()
            }
        }
    }

    private func pick_carrier() {
        CarrierPicker.shared.present { url in
            guard let url else { return }
            state.set_carrier(url: url)
            state.issue_token()
        }
    }
}
