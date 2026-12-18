import SwiftUI

// MARK: - Copy for each permission (resolved at access time, follows UI language)

extension PermissionKind {
    var icon: String {
        switch self {
        case .accessibility: return "cursorarrow.click.2"
        case .eventPosting: return "cursorarrow.motionlines"
        case .screenRecording: return "rectangle.dashed.badge.record"
        case .microphone: return "mic.fill"
        case .speechRecognition: return "waveform.badge.mic"
        case .camera: return "video.fill"
        }
    }

    var guideTitle: String {
        switch self {
        case .accessibility:
            return PermissionKind.usesProtectionOverridePane
                ? L("允许「初羽」控制这台 Mac", "Allow Fledge to control this Mac")
                : L("允许「初羽」使用辅助功能", "Allow Fledge to use Accessibility")
        case .eventPosting:
            return L("放行「初羽」的事件注入", "Allow Fledge to post events")
        case .screenRecording:
            return L("允许「初羽」录制屏幕", "Allow Fledge to record the screen")
        case .microphone:
            return L("允许「初羽」使用麦克风", "Allow Fledge to use the microphone")
        case .speechRecognition:
            return L("允许「初羽」使用语音识别", "Allow Fledge to use Speech Recognition")
        case .camera:
            return L("允许「初羽」使用摄像头", "Allow Fledge to use the camera")
        }
    }

    var waitingText: String {
        switch self {
        case .accessibility:
            return L("等待你在系统设置里允许「初羽」…", "Waiting for you to allow Fledge in System Settings…")
        case .eventPosting:
            return L("等待「事件注入」生效（同一个页面里已设为允许即可）…", "Waiting for event posting to take effect (allowed on the same pane)…")
        case .screenRecording:
            return L("等待你在屏幕录制列表里打开「初羽」…", "Waiting for you to switch Fledge on in Screen Recording…")
        case .microphone:
            return L("等待你在系统弹窗或麦克风列表里允许「初羽」…", "Waiting for you to allow Fledge in the dialog or Microphone list…")
        case .speechRecognition:
            return L("等待你在系统弹窗或语音识别列表里允许「初羽」…", "Waiting for you to allow Fledge in the dialog or Speech Recognition list…")
        case .camera:
            return L("等待你在系统弹窗或摄像头列表里允许「初羽」…", "Waiting for you to allow Fledge in the dialog or Camera list…")
        }
    }

    var grantedText: String {
        switch self {
        case .accessibility: return L("辅助功能已生效，无需重启", "Accessibility is now active — no restart needed")
        case .eventPosting: return L("辅助功能与事件注入都已生效", "Accessibility and event posting are both active")
        case .screenRecording: return L("屏幕录制已生效，无需重启", "Screen Recording is now active — no restart needed")
        case .microphone: return L("麦克风已生效", "Microphone is now active")
        case .speechRecognition: return L("语音识别已生效", "Speech Recognition is now active")
        case .camera: return L("摄像头已授权：不会持续采集；只在你明确提问需要看画面时临时拍一张，拍完立即释放", "Camera access granted — nothing is captured continuously; one snapshot is taken only on an explicit visual request and the camera is released right after")
        }
    }

    /// Short “where you are going” line shown under the title.
    var whereLine: String {
        let newPane = PermissionKind.usesProtectionOverridePane
        switch self {
        case .accessibility, .eventPosting:
            return newPane
                ? L("系统设置 › 隐私与安全性 › 系统与 App 保护覆盖", "System Settings › Privacy & Security › System & App Protection Override")
                : L("系统设置 › 隐私与安全性 › 辅助功能", "System Settings › Privacy & Security › Accessibility")
        case .screenRecording:
            return L("系统设置 › 隐私与安全性 › 屏幕录制", "System Settings › Privacy & Security › Screen Recording")
        case .microphone:
            return L("系统设置 › 隐私与安全性 › 麦克风", "System Settings › Privacy & Security › Microphone")
        case .speechRecognition:
            return L("系统设置 › 隐私与安全性 › 语音识别", "System Settings › Privacy & Security › Speech Recognition")
        case .camera:
            return L("系统设置 › 隐私与安全性 › 摄像头", "System Settings › Privacy & Security › Camera")
        }
    }

    /// Numbered, click-by-click steps for the user's exact macOS version.
    var guideSteps: [String] {
        let newPane = PermissionKind.usesProtectionOverridePane
        switch self {
        case .accessibility:
            if newPane {
                return [
                    L("切到刚打开的「系统与 App 保护覆盖」，在列表里找到「初羽」", "Switch to the System & App Protection Override pane that just opened and find “Fledge” in the list"),
                    L("点「初羽」这一行右侧的 ⓘ 按钮", "Click the ⓘ button on the right of the “Fledge” row"),
                    L("把「允许系统与 App 保护覆盖」设为允许（若同时列出「控制整台 Mac 和所有 App」，也设为允许）；弹出系统确认时点「允许」，可能需要 Touch ID 或密码", "Set “Allow System & App Protection Override” to allowed (if “Control this Mac and all apps” is also listed, allow that too); confirm “Allow” in the system prompt — Touch ID or password may be asked"),
                    L("点一下本窗口（切回初羽）——它会自动重启一次让新授权立刻生效，随即打勾 ✓，不用手动点重启", "Click this panel to switch back to Fledge — it relaunches once by itself so the grant takes effect right away and ticks ✓ (no manual relaunch needed)")
                ]
            }
            return [
                L("切到刚打开的「辅助功能」列表", "Switch to the Accessibility list that just opened"),
                L("在列表里找到「初羽」，打开它右侧的开关；列表里没有时点下方「+」，选「应用程序」里的 Fledge", "Find Fledge and turn on its switch; if it isn't listed, click “+” and choose Fledge from Applications"),
                L("不用关闭设置，这个引导窗口会自动打勾并收起", "Keep Settings open — this guide panel ticks and steps aside by itself")
            ]
        case .eventPosting:
            if newPane {
                return [
                    L("切到刚打开的「系统与 App 保护覆盖」，点「初羽」右侧的 ⓘ", "In the System & App Protection Override pane that just opened, click ⓘ next to Fledge"),
                    L("把「允许系统与 App 保护覆盖」和「控制整台 Mac 和所有 App」都设为允许（辅助功能已允许时，这一步只是补上事件注入）", "Set both “Allow System & App Protection Override” and “Control this Mac and all apps” to allowed (with Accessibility already allowed, this only adds event posting)"),
                    L("点一下本窗口（切回初羽）——它会自动重启一次让新授权立刻生效，随即打勾 ✓；也可以直接点下面「重启初羽」", "Click this panel to switch back to Fledge — it relaunches once by itself and ticks ✓; or click “Relaunch Fledge” below")
                ]
            }
            return [
                L("切到刚打开的「辅助功能」列表", "Switch to the Accessibility list that just opened"),
                L("打开「初羽」右侧的开关", "Turn on the switch next to Fledge"),
                L("若开关已经打开：点下面「重启初羽」，重启后立刻生效", "If it is already on, click “Relaunch Fledge” below — it takes effect right away")
            ]
        case .screenRecording:
            return [
                L("切到刚打开的「屏幕录制」列表", "Switch to the Screen Recording list that just opened"),
                L("在列表里打开「初羽」右侧的开关", "Turn on the switch next to Fledge"),
                L("列表里没有「初羽」时：点下方「+」→ 选「应用程序」里的 Fledge；或点下面的「在访达中显示」，把选中的 Fledge 拖进列表", "If Fledge isn't listed: click “+” and pick Fledge from Applications, or click “Reveal in Finder” below and drag Fledge into the list"),
                L("系统可能要求验证或确认；点一下本窗口（切回初羽）——若仍未生效，它会自动重启一次，随即打勾 ✓", "macOS may ask for confirmation; click this panel to switch back to Fledge — if it isn't in effect yet it relaunches once by itself and ticks ✓")
            ]
        case .microphone:
            return [
                L("在系统弹出的对话框里点「允许」", "Click “Allow” in the system dialog"),
                L("没有弹出对话框时：到「麦克风」列表打开「初羽」的开关", "If no dialog appears: turn on Fledge in the Microphone list"),
                L("已经打开过开关仍提示未允许：点「重新检查」或「重启初羽」", "If the switch is already on but still reported missing: click “Re-check” or “Relaunch Fledge”")
            ]
        case .speechRecognition:
            return [
                L("在系统弹出的对话框里点「允许」", "Click “Allow” in the system dialog"),
                L("没有弹出对话框时：到「语音识别」列表打开「初羽」的开关", "If no dialog appears: turn on Fledge in the Speech Recognition list"),
                L("已经打开过开关仍提示未允许：点「重新检查」或「重启初羽」", "If the switch is already on but still reported missing: click “Re-check” or “Relaunch Fledge”")
            ]
        case .camera:
            return [
                L("在系统弹出的对话框里点「允许」", "Click “Allow” in the system dialog"),
                L("没有弹出对话框时：到「摄像头」列表打开「初羽」的开关（该列表只显示请求过权限的应用，没有“+”可手动添加）", "If no dialog appears: turn on Fledge in the Camera list (it only shows apps that have asked — there is no “+” button)"),
                L("允许后回到初羽并再次提问；它只临时拍一张就立即关闭并释放摄像头", "After allowing, return to Fledge and ask again — it takes one snapshot and releases the camera right away")
            ]
        }
    }

    /// Whether “Reveal in Finder” helps for this kind.
    var canRevealInFinder: Bool {
        switch self {
        case .accessibility, .eventPosting, .screenRecording: return true
        case .microphone, .speechRecognition, .camera: return false
        }
    }
}

// MARK: - Floating guide panel

/// Always-on-top walkthrough shown while a system permission is being
/// granted. It sits beside System Settings, lists the exact clicks, watches
/// the live grant state and flips to a green ✓ by itself.
struct PermissionGuideView: View {
    @ObservedObject var permissions: PermissionManager

    var body: some View {
        ZStack {
            AppBackground()
            if let kind = permissions.guide {
                activeBody(kind)
            } else if let done = permissions.lastGrantedKind {
                grantedBody(done)
            } else {
                Color.clear
            }
        }
        .frame(width: 396, height: 616)
    }

    // MARK: Active

    private func activeBody(_ kind: PermissionKind) -> some View {
        let steps = kind.guideSteps
        return VStack(alignment: .leading, spacing: 12) {
            header(kind)
            statusPill(kind, granted: false)
            stepsCard(steps)
            if permissions.guideWaitedLong {
                relaunchHint(kind)
            }
            Spacer(minLength: 0)
            actionButtons(kind)
        }
        .padding(20)
        .frame(width: 396, height: 616, alignment: .topLeading)
    }

    private func header(_ kind: PermissionKind) -> some View {
        HStack(alignment: .top, spacing: 11) {
            ZStack {
                Circle().fill(LinearGradient(colors: [Color(hex: 0x64B6FF), Palette.blue], startPoint: .top, endPoint: .bottom))
                Image(systemName: kind.icon).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)
            .shadow(color: Palette.blue.opacity(0.28), radius: 6, y: 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(L("一键授权引导", "Permission guide")).font(Typo.caption(10.5)).foregroundStyle(Palette.ink3)
                Text(kind.guideTitle).font(Typo.semibold(14.5)).foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(kind.whereLine).font(Typo.caption(10.5)).foregroundStyle(Palette.blueDeep)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Button {
                permissions.dismissGuide()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .help(L("稍后再说，关闭引导", "Close the guide for now"))
        }
    }

    private func statusPill(_ kind: PermissionKind, granted: Bool) -> some View {
        HStack(spacing: 8) {
            if granted {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.mint)
                Text(kind.grantedText).font(Typo.semibold(12)).foregroundStyle(Palette.ink)
            } else {
                ProgressView().controlSize(.small).scaleEffect(0.72).frame(width: 14, height: 14)
                Text(kind.waitingText).font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                Spacer(minLength: 0)
                Text(L("自动检测中", "Watching")).font(Typo.caption(10)).foregroundStyle(Palette.blueDeep)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(granted ? Palette.mint.opacity(0.17) : Palette.blue.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((granted ? Palette.mint : Palette.blue).opacity(0.45), lineWidth: 1)
        )
    }

    private func stepsCard(_ steps: [String]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, text in
                HStack(alignment: .top, spacing: 9) {
                    Text("\(index + 1)")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.blueDeep)
                        .frame(width: 19, height: 19)
                        .background(Circle().fill(Palette.blue.opacity(0.14)))
                    Text(text)
                        .font(Typo.caption(11.5))
                        .foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 1)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glass(radius: 16, tint: 0.5)
    }

    private func relaunchHint(_ kind: PermissionKind) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.amberDeep)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("已在系统设置里设为允许，但这里还显示未授权？", "Already set to allowed in System Settings, but still shown as missing here?"))
                        .font(Typo.semibold(11.5)).foregroundStyle(Palette.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("这是 macOS 27 的机制：新授权只对重启后的初羽生效。点一下本窗口切回初羽即自动重启生效；也可点「重启初羽」——不用重装，也不用重新授权。", "That's how macOS 27 works: a new grant only applies to a freshly launched Fledge. Click this panel to switch back and it relaunches by itself — or hit “Relaunch Fledge” below. No reinstall, no re-grant."))
                        .font(Typo.caption(10.5)).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.amber.opacity(0.17)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.amber.opacity(0.45), lineWidth: 1))
    }

    private func actionButtons(_ kind: PermissionKind) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Button {
                    permissions.openSettings(for: kind)
                } label: {
                    Label(L("打开系统设置", "Open System Settings"), systemImage: "gearshape.fill")
                }
                .buttonStyle(GlassButtonStyle(prominent: true, radius: 12, hPadding: 12, vPadding: 8, fontSize: 12))

                Button(L("重新检查", "Re-check")) {
                    permissions.recheckGuide()
                }
                .buttonStyle(GlassButtonStyle(radius: 12, hPadding: 11, vPadding: 8, fontSize: 12))

                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                if kind.canRevealInFinder {
                    Button(L("在访达中显示", "Reveal in Finder")) {
                        permissions.revealAppInFinder()
                    }
                    .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 10, vPadding: 6, fontSize: 11))
                    .help(L("列表里找不到「初羽」时，把访达中选中的 Fledge 拖进列表即可", "If Fledge isn't listed, drag the revealed Fledge into the list"))
                }
                Button {
                    permissions.relaunch()
                } label: {
                    Label(L("重启初羽", "Relaunch Fledge"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(GlassButtonStyle(radius: 11, hPadding: 10, vPadding: 6, fontSize: 11))
                .help(kind.needsFreshProcess
                      ? L("设为允许后切回初羽会自动重启生效；也可以现在手动重启", "Switching back to Fledge relaunches it automatically; you can also relaunch now")
                      : L("授权已设置但仍提示未授权时，重启初羽即可生效", "When a grant is set but still reported missing, relaunching applies it"))

                Spacer(minLength: 0)
            }
            Text(kind.needsFreshProcess
                 ? L("这个窗口会一直浮在系统设置上方；授权生效后自动打勾并收起。点一下本窗口切回初羽，权限未生效时会自动重启一次。", "This panel floats above System Settings; it ticks and closes itself once the grant applies. Clicking it returns to Fledge, which relaunches once if the grant isn't in effect yet.")
                 : L("这个窗口会一直浮在系统设置上方；检测到授权后自动打勾并收起，不用手动关闭。", "This panel floats above System Settings; it ticks and closes itself once the grant is detected."))
                .font(Typo.caption(10))
                .foregroundStyle(Palette.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Granted

    private func grantedBody(_ kind: PermissionKind) -> some View {
        VStack(spacing: 13) {
            Spacer(minLength: 0)
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [Palette.mintBright, Palette.mint], startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "checkmark").font(.system(size: 32, weight: .bold)).foregroundStyle(.white)
            }
            .frame(width: 74, height: 74)
            .shadow(color: Palette.mint.opacity(0.35), radius: 12, y: 5)

            Text(L("已获得授权", "Permission granted")).font(Typo.title(21)).foregroundStyle(Palette.ink)
            Text(kind.grantedText).font(Typo.semibold(12.5)).foregroundStyle(Palette.mintDeep)
                .multilineTextAlignment(.center)
            Text(L("现在可以回到初羽，重新发送刚才的指令。", "Head back to Fledge and resend your command."))
                .font(Typo.caption(11.5)).foregroundStyle(Palette.ink2)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(width: 396, height: 616)
    }
}
