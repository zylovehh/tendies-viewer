//
//  SettingsView.swift
//  blobswap
//
//  Created by ruter on 12.12.26.
//

import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var state: AppState
    
    @AppStorage("ka_on") private var ka_on = true
    @AppStorage("dismiss_after_import") private var dismiss_after_import = false
    
    @State private var show_confirm_1: Bool = false // clear token
    @State private var show_confirm_2: Bool = false // respring
    
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        if let url = URL(string: "https://github.com/rooootdev/blobswap"),
                           UIApplication.shared.canOpenURL(url) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack {
                            if let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
                               let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                               let files = primary["CFBundleIconFiles"] as? [String],
                               let icon = files.last,
                               let img = UIImage(named: icon) {
                                Image(uiImage: img)
                                    .resizable()
                                    .frame(width: 45, height: 45)
                                    .cornerRadius(12)
                            }
                            
                            VStack(alignment: .leading) {
                                Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                                     ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
                                     ?? "Unknown App")
                                .font(.headline)
                                
                                Text("\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            
                            Spacer()
                            
                            Image(systemName: "chevron.right")
                                .fontWeight(.semibold)
                                .foregroundStyle(.tertiary)
                                .imageScale(.small)
                        }
                    }
                    .foregroundColor(.primary)
                } footer: {
                    Text("汉化修复版，基于 rooootdev/blobswap（GPL-3.0）。原版好用记得去 GitHub 点星。")
                }
                
                Section {
                    TextField("路径", text: $state.path)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                } header: {
                    Label("目标路径", systemImage: "mappin.and.ellipse")
                } footer: {
                    Text("改这个路径可能导致功能失效，别乱改。")
                }
                
                Section {
                    HStack {
                        if state.hide_token {
                            if state.token != "获取令牌失败。" && state.token != "Failed to get token." {
                                SecureField("令牌", text: .constant(state.token))
                                    .disabled(true)
                            } else {
                                Text(state.token)
                            }
                        } else {
                            Text(state.token.isEmpty ? "还没令牌。" : state.token)
                        }
                        
                        Spacer()
                        
                        Button {
                            UIPasteboard.general.string = state.token
                        } label: {
                            Image(systemName: "document.on.document")
                        }
                    }
                    .contextMenu {
                        Text("类别：\(state.token.split(separator: ";").first { $0.contains("com.apple") }.map(String.init) ?? "无")")
                        Text("路径：\(state.token.split(separator: ";").last.map(String.init) ?? "无")")
                        
                        Button {
                            UIPasteboard.general.string = state.token
                        } label: {
                            Label("复制令牌", systemImage: "doc.on.doc")
                        }
                    }
                    .lineLimit(1)
                    
                    if !state.valid {
                        Button {
                            state.issue_token()
                        } label: {
                            Text(state.token.isEmpty ? "获取令牌" : (state.token == "获取令牌失败。" || state.token == "Failed to get token.") ? "重试" : "重新获取令牌")
                        }
                    } else {
                        Button {
                            show_confirm_1 = true
                        } label: {
                            Text("清除令牌")
                        }
                        .foregroundColor(.red)
                    }
                } header: {
                    Label("令牌", systemImage: "lock.shield")
                } footer: {
                    if !state.valid && !state.token.isEmpty && state.token != "获取令牌失败。" && state.token != "Failed to get token." {
                        Text("当前令牌已失效。")
                    }
                }
                
                Group {
                    Section {
                        if let carrier = state.carrier_path {
                            Text(carrier)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)

                            Button("更换载体文件夹") {
                                pick_carrier()
                            }

                            Button("清除载体文件夹", role: .destructive) {
                                state.clear_carrier()
                            }
                        } else {
                            Button("选择载体文件夹") {
                                pick_carrier()
                            }
                        }
                    } header: {
                        Label("载体文件夹", systemImage: "folder")
                    } footer: {
                        Text("在「我的 iPhone」下面随便选一个文件夹当载体，内容不会被读取。")
                    }
                    
                    Section {
                        PlainToggle(text: "启动时自动获取令牌", infoType: .info, infoMessage: "打开后，启动时如果没有令牌或令牌失效，会自动重新获取。", isOn: $state.auto_token)
                        
                        PlainToggle(text: "后台保活", infoType: .info, infoMessage: "打开后，关掉界面 App 还在后台运行，保持活跃。", isOn: $ka_on)
                            .onChange(of: ka_on) { _, enabled in
                                if enabled {
                                    live()
                                } else {
                                    let_die()
                                }
                            }
                        
                        PlainToggle(text: "导入后自动关闭", infoType: .info, infoMessage: "打开后，从壁纸库导入 .tendies 后会自动关掉壁纸库页面。", isOn: $dismiss_after_import)
                    }
                }
                .listSectionSpacing(10)
                
                Section {
                    Button {
                        show_confirm_2 = true
                    } label: {
                        Text("注销桌面")
                    }
                } header: {
                    Label("工具", systemImage: "wrench.and.screwdriver")
                } footer: {
                    Text("注销桌面方法来自 [neon](https://github.com/neonmodder123)，Swift 实现来自 [skadz](https://github.com/skadz108)。")
                }
                
                Section {
                    Credit(name: "roooot", role: "原版作者", profile: URL(string: "https://github.com/rooootdev")!)
                    Credit(name: "lost", role: "hotd0g", profile: URL(string: "https://github.com/lostfnm")!)
                    Credit(name: "jailbreak.party", role: "界面组件 PartyUI", profile: URL(string: "https://github.com/jailbreakdotparty")!)
                    Credit(name: "SerStars", role: "壁纸仓库", profile: URL(string: "https://github.com/SerStars")!)
                } header: {
                    Label("鸣谢", systemImage: "person.3")
                }
            }
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack {
                        Button {
                            dismiss()
                        } label: {
                            Text("完成")
                        }
                    }
                }
            }
            .alert("确定吗？", isPresented: $show_confirm_1) {
                Button("确定", role: .destructive) {
                    state.token = ""
                }
            } message: {
                Text("确定要清除令牌吗？")
            }
            .alert("确定吗？", isPresented: $show_confirm_2) {
                Button("取消") {
                    show_confirm_2 = false
                }
                
                Button("确定") {
                    state.respring()
                }
            } message: {
                Text("确定要注销桌面吗？")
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

struct Credit: View {
    let name: String
    let role: String
    let profile: URL

    private var pfp: URL? {
        URL(string: profile.absoluteString + ".png")
    }

    var body: some View {
        HStack(alignment: .top) {
            AsyncImage(url: pfp) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                ProgressView()
            }
            .frame(width: 40, height: 40)
            .clipShape(Circle())

            VStack(alignment: .leading) {
                Text(name)
                    .font(.headline)

                Text(role)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            Spacer()
        }
        .onTapGesture {
            UIApplication.shared.open(profile)
        }
    }
}
