//
//  CarrierPicker.swift
//  blobswap 汉化修复版
//
//  载体文件夹选择器。原版用 SwiftUI 的 fileImporter 从弹窗里拉起，
//  在部分系统上点「打开」没反应、选不上。这里改成直接用系统
//  UIDocumentPickerViewController 呈现，asCopy 明确传 false，
//  选中后回调文件夹地址。
//

import UIKit
import UniformTypeIdentifiers

final class CarrierPicker: NSObject, UIDocumentPickerDelegate {
    static let shared = CarrierPicker()

    private var completion: ((URL?) -> Void)?

    /// 打开文件夹选择器，选好后回调文件夹地址；取消则回调 nil。
    func present(completion: @escaping (URL?) -> Void) {
        self.completion = completion

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.modalPresentationStyle = .formSheet

        guard let top = Self.topViewController() else {
            print("(bs) 找不到顶层界面，无法打开文件夹选择器")
            self.completion = nil
            completion(nil)
            return
        }

        print("(bs) 打开载体文件夹选择器…")
        top.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let url = urls.first
        print("(bs) 已选择载体文件夹：\(url?.path ?? "无")")
        completion?(url)
        completion = nil
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        print("(bs) 已取消选择载体文件夹")
        completion?(nil)
        completion = nil
    }

    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap { $0.windows }.first { $0.isKeyWindow }
            ?? scenes.first?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
