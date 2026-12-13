//
//  blobswap.swift
//  blobswap
//
//  Created by ruter on 12.12.26.
//

import SwiftUI
import UniformTypeIdentifiers
import Darwin

var pipe = Pipe()
var sema = DispatchSemaphore(value: 0)
var fm = FileManager.default

@main
struct blobswap: App {
    @StateObject private var state = AppState.shared
    
    init() {
        if !is_debugged() {
            setvbuf(stdout, nil, _IONBF, 0)
            dup2(pipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        }
        
        if UserDefaults.standard.bool(forKey: "ka_on") {
            live()
        }
        
        let fix = class_getInstanceMethod(UIDocumentPickerViewController.self, #selector(UIDocumentPickerViewController.fix_init(forOpeningContentTypes:asCopy:)))!
        let og = class_getInstanceMethod(UIDocumentPickerViewController.self, #selector(UIDocumentPickerViewController.init(forOpeningContentTypes:asCopy:)))!
        method_exchangeImplementations(og, fix)
    }
    
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(state)
                .onAppear {
                    var size = 0
                    sysctlbyname("hw.machine", nil, &size, nil, 0)

                    var machine = [CChar](repeating: 0, count: size)
                    sysctlbyname("hw.machine", &machine, &size, nil, 0)

                    let model = String(cString: machine)
                    let version = ProcessInfo.processInfo.operatingSystemVersion

                    print("(bs) \(model) (\(version.majorVersion).\(version.minorVersion).\(version.patchVersion))")
                    
                    if get_entitlement_val("com.apple.developer.siri") {
                        print("(bs) 已带 Siri 权限")
                    } else {
                        print("(bs) 缺 Siri 权限，签名时要带上")
                    }

                    if state.valid {
                        print("(bs) 使用已保存的有效令牌")
                    } else if state.auto_token {
                        state.issue_token()
                    }
                }
                .onOpenURL { url in
                    guard is_pb_archive(url) else {
                        print("(bs) 不是壁纸包，已忽略：\(url.lastPathComponent)")
                        return
                    }

                    state.append_poster_file(url)
                }
                .overlay {
                    if state.show_respring {
                        RespringView()
                            .brightness(-1.0)
                            .ignoresSafeArea()
                            .onAppear {
                                print("(respring) 正在注销桌面…")
                            }
                    }
                }
        }
    }
}

extension UIDocumentPickerViewController {
    @objc func fix_init(forOpeningContentTypes contentTypes: [UTType], asCopy: Bool) -> UIDocumentPickerViewController {
        let should_copy = contentTypes.contains(.folder) ? false : true
        return fix_init(forOpeningContentTypes: contentTypes, asCopy: should_copy)
    }
}
