import SwiftUI

/// Full disclaimer text (HAo Music's shape, Live's clauses). Bump
/// `version` whenever the terms change in substance: every user is
/// asked to accept again on next launch.
enum Disclaimer {
    static let version = 1
    static let acceptedVersionKey = "disclaimer.acceptedVersion"

    struct Clause: Identifiable {
        let id: Int
        let title: String
        let body: String
    }

    static let summary = "使用 HAo Live 前，请仔细阅读以下条款。点按“同意并继续”即表示你已阅读、理解并接受全部内容。"

    static let clauses: [Clause] = [
        Clause(id: 1, title: "软件性质",
               body: "HAo Live 是开源的非官方第三方直播客户端，与虎牙、斗鱼、哔哩哔哩、抖音、快手等直播平台及其关联公司均无隶属、合作、授权或背书关系。上述名称与商标归各自权利人所有，仅用于说明兼容的服务。"),
        Clause(id: 2, title: "内容与版权",
               body: "HAo Live 不存储、上传或分发任何直播内容。直播画面、弹幕、封面、标题等均由各直播平台实时提供，版权归原权利人所有。"),
        Clause(id: 3, title: "第三方来源",
               body: "播放地址、直播间信息与回放通过各平台的非官方接口获取，不由 HAo Live 提供或控制，其可用性、准确性与合法性均无法保证，请自行判断，并遵守所在地法律法规。"),
        Clause(id: 4, title: "账号风险",
               body: "本应用不要求登录，不收集账号信息；但通过非官方接口访问平台服务可能不符合相关平台的用户协议。"),
        Clause(id: 5, title: "数据与隐私",
               body: "HAo Live 不设服务器，不收集个人信息或使用数据。收藏、历史、搜索记录与设置只保存在本机。检查更新时会访问 GitHub。"),
        Clause(id: 6, title: "直播回放",
               body: "回放内容来自各平台公开的录播接口，仅供你在本机观看，不得传播、分享或用于商业用途。"),
        Clause(id: 7, title: "用途与许可",
               body: "本项目以个人学习、研究与交流为目的开发。请勿将本软件用于违反法律法规或侵犯他人合法权益的用途；通过本软件获取的直播、弹幕、封面等内容不得用于商业用途或二次传播。本软件以 GNU AGPL v3.0 许可证发布，使用、修改与分发须遵守该许可证。"),
        Clause(id: 8, title: "无担保与责任限制",
               body: "本软件按“现状”提供，不保证持续可用、没有错误或适合特定用途。在法律允许的范围内，开发者不对因使用或无法使用本软件造成的任何直接或间接损失承担责任，包括但不限于数据丢失或设备问题。"),
        Clause(id: 9, title: "权利通知",
               body: "如果你认为本项目侵犯了你的合法权益，请通过 GitHub Issues 联系开发者，核实后将及时处理。"),
        Clause(id: 10, title: "条款变更",
               body: "本声明可能随版本更新而修订，修订后会再次请求你确认。如不同意本声明的任何内容，请停止使用并删除本软件。"),
    ]
}

/// Disclaimer page (HAo Music's DisclaimerView). With `onAgree` it
/// is the first-launch gate; without it it is a read-only page with
/// a close button.
struct DisclaimerView: View {
    var onAgree: (() -> Void)? = nil
    var onDecline: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var showsDeclineNotice = false

    private var isGate: Bool { onAgree != nil }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: "exclamationmark.shield")
                            .font(.system(size: 34, weight: .medium))
                            .foregroundStyle(HaoLiveDesign.liveRed)
                            .accessibilityHidden(true)
                        Text("免责声明")
                            .font(.system(size: 28, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(Disclaimer.summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(Disclaimer.clauses) { clause in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(clause.id). \(clause.title)")
                                .font(.headline)
                            Text(clause.body)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
        }
        .interactiveDismissDisabled(isGate)
        .alert("需要同意免责声明", isPresented: $showsDeclineNotice) {
            Button("返回阅读", role: .cancel) {}
        } message: {
            Text("同意后才能使用 HAo Live。如不同意，请关闭并删除本应用。")
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let onAgree {
            VStack(spacing: 10) {
                Button(action: onAgree) {
                    Text("同意并继续")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(HaoLiveDesign.liveRed)
                Button("不同意") {
                    if let onDecline { onDecline() } else { showsDeclineNotice = true }
                }
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        } else {
            Button {
                dismiss()
            } label: {
                Text("关闭")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
            }
            .buttonStyle(.bordered)
        }
    }
}
