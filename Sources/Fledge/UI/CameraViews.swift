import SwiftUI
import AppKit

// MARK: - Quiet snapshot status (no camera switch)

/// Non-interactive status line for the on-demand camera snapshot.
///
/// There is deliberately **no camera on/off switch** in the console or the
/// popover: the capability lives in Settings › Privacy, the camera stays off
/// by default, and it only opens briefly for a single still frame when the
/// user explicitly asks a visual question (e.g. "我手里拿的是什么").
struct CameraSnapshotNotice: View {
    @ObservedObject var model: AppModel
    /// Jump straight to Fledge's own Settings › Privacy pane (where the
    /// on-demand snapshot switch lives) — never macOS System Settings.
    var openPrivacySettings: (() -> Void)? = nil

    var body: some View {
        if model.cameraBusy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).scaleEffect(0.68)
                Text(model.camera.state == .requestingPermission
                     ? L("正在请求摄像头权限：请在系统弹窗里点「允许」，授权后只拍一张并立即关闭…",
                         "Requesting camera permission: click “Allow” in the system dialog — one snapshot is taken and the camera is released right after…")
                     : L("正在临时拍摄一张当前画面…（拍完立即关闭摄像头）",
                         "Taking one temporary snapshot… (the camera is released right after)"))
                    .font(Typo.caption(11))
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glass(radius: 12, tint: 0.4)
            .accessibilityElement(children: .combine)
        } else if let note = model.cameraNotice, !note.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.blue)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 6) {
                    Text(note)
                        .font(Typo.caption(11))
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.cameraSwitchOffNotice, let openPrivacySettings {
                        Button(L("去隐私设置", "Open Privacy Settings"), action: openPrivacySettings)
                            .buttonStyle(GlassButtonStyle(prominent: true, radius: 10, hPadding: 10, vPadding: 4, fontSize: 10.5))
                    }
                }
                Spacer(minLength: 0)
                Button { model.cameraNotice = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Palette.ink3)
                }
                .buttonStyle(.plain)
                .help(L("关闭提示", "Dismiss"))
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .glass(radius: 12, tint: 0.4)
        }
    }
}

// MARK: - Settings › Privacy permission status

/// Inline system-permission status shown under the Privacy switch for
/// on-demand camera snapshots. It never turns the camera on; it only reflects
/// macOS camera authorization and offers the guided route to the Camera pane.
struct CameraPrivacyStatusNote: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(alignment: .center, spacing: 7) {
            Circle()
                .fill(model.permissions.camera ? Palette.mint : Palette.amber)
                .frame(width: 6, height: 6)
            Text(model.permissions.camera
                 ? L("系统摄像头权限：已允许（一次授权长期有效，之后无需打开「相机」App）。摄像头仍保持关闭，只有你明确提问（如“我手里拿的是什么”）时才临时拍一张，拍完立即释放。",
                     "macOS camera permission: allowed — a one-time grant with no need to open the Camera app. The camera still stays off; it only opens briefly for one still when you explicitly ask (e.g. “What am I holding?”), then releases right away.")
                 : L("系统摄像头权限：尚未允许。macOS 的摄像头列表只列出请求过权限的应用，且没有手动“+”添加按钮：点右侧「请求权限」触发系统「允许」弹窗；若之前点过「不允许」，会跳到「系统设置 › 隐私与安全性 › 摄像头」，把「初羽」的开关打开即可。",
                     "macOS camera permission: not allowed yet. macOS only lists apps that have asked, with no “+” button: click “Request permission” to show the system Allow dialog; if it was denied before, this opens System Settings › Privacy & Security › Camera — just switch Fledge on there."))
                .font(Typo.caption(11))
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if !model.permissions.camera {
                Button(L("请求权限", "Request permission")) { model.requestCameraPermission() }
                    .buttonStyle(GlassButtonStyle(prominent: true, radius: 10, hPadding: 10, vPadding: 5, fontSize: 11))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }
}
