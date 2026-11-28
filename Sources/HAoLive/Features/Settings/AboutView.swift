// AboutView.swift
// HAo Live — about page, mirroring HAo Music's AboutView: header
// (app icon + name + subtitle), version/build/developer rows, update
// row, project links, licenses page, disclaimer sheet. Live has no
// website, so there is no 官网 row. The update row itself lives in
// SettingsView (it owns the update state) and is passed in.

import SwiftUI

/// Product facts shown on the About page. Version and build come from
/// the bundle; the links are HAo Live's own repository.
struct HAoLiveAboutInfo {
    let version: String
    let build: String

    var name: String { "HAo Live" }
    var developer: String { "HAo / lauranthao" }
    var repository: String { "lauranthao/HAoLive" }

    var repositoryURL: URL? { URL(string: "https://github.com/lauranthao/HAoLive") }
    var issuesURL: URL? { repositoryURL?.appendingPathComponent("issues") }
    var releasesURL: URL? { repositoryURL?.appendingPathComponent("releases") }

    /// `host/path` without scheme or trailing slash, for compact display.
    static func displayAddress(_ url: URL) -> String {
        var text = (url.host ?? "") + url.path
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }
}

/// About section: header, version rows, update row, changelog link,
/// project links, the licenses page and the disclaimer button.
struct AboutSections<UpdateRow: View>: View {
    let info: HAoLiveAboutInfo
    @ViewBuilder let updateRow: () -> UpdateRow
    @State private var showsDisclaimer = false

    var body: some View {
        Section {
            AboutHeader(info: info)

            Group {
                LabeledContent { Text(info.version) } label: { Label("版本", systemImage: "number") }
                LabeledContent { Text(info.build) } label: { Label("构建号", systemImage: "hammer") }
                LabeledContent { Text(info.developer) } label: { Label("开发者", systemImage: "person") }
            }
            .textSelection(.enabled)

            updateRow()

            NavigationLink { ChangelogView() } label: {
                Label("更新日志", systemImage: "list.bullet.rectangle")
            }

            if let url = info.repositoryURL {
                AboutLinkRow(title: "GitHub 仓库", systemImage: "chevron.left.forwardslash.chevron.right",
                             detail: info.repository, url: url)
            }
            if let url = info.issuesURL {
                AboutLinkRow(title: "问题反馈", systemImage: "exclamationmark.bubble", detail: nil, url: url)
            }
            if let url = info.releasesURL {
                AboutLinkRow(title: "版本发布", systemImage: "shippingbox", detail: nil, url: url)
            }

            NavigationLink { LicensesView() } label: {
                Label("开源许可与致谢", systemImage: "doc.text")
            }

            Button {
                showsDisclaimer = true
            } label: {
                Label("查看完整免责声明", systemImage: "exclamationmark.shield")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } header: {
            Text("关于")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                Text("HAo Live 以 GNU AGPL v3.0 开源。")
                Text("HAo Live 参考 Pure Live 的功能设计，界面与实现均为 HAo 自己所写；不登录，不上传任何数据。直播内容版权归原权利人所有。")
            }
        }
        .sheet(isPresented: $showsDisclaimer) {
            DisclaimerSheet()
        }
    }
}

private struct AboutHeader: View {
    let info: HAoLiveAboutInfo

    var body: some View {
        VStack(spacing: 10) {
            HAoLiveAppIconImage()
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text(info.name)
                .font(.title2.bold())
            Text("多平台直播客户端")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

private struct HAoLiveAppIconImage: View {
    var body: some View {
        if let icon = Self.primaryIcon {
            Image(uiImage: icon)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            Image(systemName: "play.tv")
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(.tint)
        }
    }

    private static let primaryIcon: UIImage? = {
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            guard let icons = Bundle.main.object(forInfoDictionaryKey: key) as? [String: Any],
                  let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
                  let name = (primary["CFBundleIconFiles"] as? [String])?.last,
                  let image = UIImage(named: name) else { continue }
            return image
        }
        return nil
    }()
}

private struct AboutLinkRow: View {
    let title: LocalizedStringKey
    let systemImage: String
    let detail: String?
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 12) {
                Label(title, systemImage: systemImage)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text(url.absoluteString))
    }
}

private struct DisclaimerSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("HAo Live 以 GNU AGPL v3.0 开源。")
                    Text("HAo Live 是非官方的第三方直播客户端，与各直播平台无关。参考 Pure Live 的功能设计，界面与实现均为 HAo 自己所写。")
                    Text("本应用不要求登录，不收集、不上传任何数据。直播内容与数据均来自各直播平台，版权归原权利人所有。")
                    Text("使用本应用即表示你同意遵守各平台的使用条款，并自行承担使用风险。")
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("免责声明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// This app's own release notes (what changed in each build).
/// Kept in step with the README changelog — every build bump
/// updates both in the same commit, newest first.
struct ChangelogView: View {
    var body: some View {
        List {
            Section("0.1.0 build 32") {
                Text("只修编译：新加的填充输入框样式写错了协议里的类型名，构建因此编不过；改一个词，别的没动。")
            }
            Section("0.1.0 build 31") {
                Text("只修编译：卡顿重连的 12 秒刷新超时原来把“刷新地址的函数”直接传进并行任务组，Xcode 26.2 判定有数据竞争风险、整批 20 个文件都编不过。改成任务组只抓播放器自己、回到主线程再调刷新函数，刷新逻辑本身没动。")
            }
            Section("0.1.0 build 30") {
                Text("全 app 界面走查修粗糙：平台色文字按对比度调过（深色底黑字看不清的、浅色底白字看不清的都改到能看清，粉丝牌同款算法）。画质行不再把线路名写两遍。播放器控制栏改回滑入滑出（顶栏从上、底栏从下）。三个输入框换成和搜索框一样的填充样式，两个“发送”按钮统一成红胶囊。五页头部间距、圆角、边距按 4px 网格对齐。分区房间页“加载更多”失败也显示“加载失败，点此重试”。搜索主播行头像换成带重试的共用组件。弹幕描边改成硬描边。弹幕列表不再每条都播插入动画。壁纸遮罩改成上密下稀的渐变，照片在中间露出来。历史行和主播名统一字重。删了没人用的设计 token。")
            }
            Section("0.1.0 build 29") {
                Text("备份导出/导入修了：分享和文件选择改从最顶层界面弹出——原来从根界面弹，设置本身就是个弹层，根界面正在显示它，分享和选择就被系统悄悄丢掉，导出只有一句“已保存”的提示、导入按了没反应、按钮一直灰着。抖音卡顿修了：播放中加了三道卡顿看门狗，位置 4 秒不动先显示“正在重连”，12 秒还不动就重连；10 秒没新画面、缓冲 12 秒没数据也一样重连。重连先换新地址、再换线路、再重建播放器，750 毫秒、2 秒各重试一轮，还不行才报错。抖音原画是 HEVC 的先播 H.264 那条；抖音的地址有效期改 10 分钟才续，不中途重开；抖音的 FLV 不再走拼接中转，直接播。")
            }
            Section("0.1.0 build 28") {
                Text("弹幕按平台颜色和头衔：飞过的弹幕只显示消息内容，颜色按平台来（B站彩色弹幕、斗鱼颜色、虎牙字体颜色）。弹幕列表里名字按平台颜色显示，斗鱼名字前面加“Lv.N”，粉丝牌带平台渐变色（B站拿牌子原生的颜色，斗鱼/虎牙按等级变色），名字颜色不够清楚时自动调亮或调暗。")
            }
            Section("0.1.0 build 27") {
                Text("分区刷新修了：刷新时接口偶尔回一个空列表，以前直接拿空列表把原来有的数据盖掉，刷一下分区就没了；现在回空就不盖，原来的数据留着，只有第一次加载没数据才显示空。分区和分区里的房间都一样。")
            }
            Section("0.1.0 build 26") {
                Text("壁纸修了：照片改贴在每个页面后面——以前贴在 TabView 后面，被导航栏盖住，选了也不显示。备份导出/导入按 Pure Live 重做：先写进 app 的“备份”文件夹再分享出去，导入用系统文件选择器、读文件不卡界面，一次只能做一个。壁纸前面不加图标。全 app 按钮和开关改成红色。加载更多按钮居中，历史/搜索行的边距和其他页面对齐。")
            }
            Section("0.1.0 build 25") {
                Text("直播间新增直播回放：虎牙、斗鱼、哔哩哔哩、SOOP、CHZZK 五个平台的房间里，弹幕面板多一个“直播回放”页签（其他平台没有），点一条回放就在本直播间里播，带进度条、快进快退和回到直播；多分集的回放先选分集再播。")
            }
            Section("0.1.0 build 24") {
                Text("新增数据备份：设置里导出备份（收藏、历史、搜索记录和设置存成一个 JSON 文件），导入时先校验、再确认，导入后覆盖当前数据；新增壁纸：设置 → 外观 → 壁纸，从相册选一张照片做五个页面的背景（带可读性遮罩，直播间里不显示）。")
            }
            Section("0.1.0 build 23") {
                Text("直播间关闭学 Music：下滑关闭，关闭时缩回点开的那张封面（iOS 18 缩放动画，iOS 17 走系统下滑关闭）；播放历史每行加上 16:9 封面；清空历史从顶栏挪到列表底部，齿轮单独留在顶栏；关于页补上检查更新、更新日志、开源许可与致谢的图标；修了在线更新点不开的问题。")
            }
            Section("0.1.0 build 22") {
                Text("在线更新做成 Music 那样：app 内就能下 IPA，装了 TrollStore 点一下自动安装，没装就下载 IPA 再分享给签名工具；启动时静默检查，有新版自动弹出来。")
            }
            Section("0.1.0 build 21") {
                Text("抖音弹幕按参照重写（签名、心跳、ACK、双 host）；虎牙弹幕断线自动重连；抖音播放地址加 lease，过期前刷新；直播封面统一 16:9。")
            }
            Section("0.1.0 build 20") {
                Text("搜索修了。虎牙、斗鱼、快手三站的搜索接口全部更新，主播页现在真的按人搜，不再和房间页返回同一份结果。")
            }
            Section("0.1.0 build 19") {
                Text("全屏退出不再黑屏；抖音取流改走 reflow 接口；斗鱼弹幕改走 WebSocket；工具箱支持粘贴分享链接与短链；分区与热门换各站原版 logo；关于页重做；显示数据加了开关。")
            }
            Section("0.1.0 build 18") {
                Text("丢帧修了，渲染更新不再合并丢帧。")
            }
            Section("0.1.0 build 17") {
                Text("诊断 tag 常驻画面，显示解码器与硬件解码开关状态。")
            }
            Section("0.1.0 build 16") {
                Text("播放器只显示最新帧，缓冲恢复 6 秒 / 32MB。")
            }
            Section("0.1.0 build 15") {
                Text("诊断 tag 加上下载速度与丢帧数。")
            }
            Section("0.1.0 build 14") {
                Text("诊断 tag 加上缓冲状态。")
            }
            Section("0.1.0 build 13") {
                Text("渲染上下文修复，GPU 渲染恢复；热门改轮询合并；抖音取流修复。")
            }
            Section("0.1.0 build 12") {
                Text("14 个平台的取流与图片逐站重审；收藏页对齐修复；播放器画面直接显示渲染路径与解码器。")
            }
            Section("0.1.0 build 11") {
                Text("播放器统一为 mpv 单引擎；34 个平台接入；全 app 视觉对齐。")
            }
            Section("0.1.0 build 10") {
                Text("mpv GPU 渲染；抖音 reflow 取流；斗鱼 did 与 lease 刷新。")
            }
            Section("0.1.0 build 9") {
                Text("HLS 走系统播放器打头；mpv 720p 零拷贝渲染；斗鱼重试；抖音签名；分类页；房间操作进菜单。")
            }
            Section("0.1.0 build 8") {
                Text("mpv 渲染闪退修了；回调 retain；在线更新比版本号与构建号。")
            }
            Section("0.1.0 build 7") {
                Text("收藏实时更新、标签与排序；热门/分类/搜索分页；弹幕滚动 lanes 与完整设置；工具箱；历史按条数保留。")
            }
            Section("0.1.0 build 6") {
                Text("mpv 播放器（系统播放器兜底）；虎牙/斗鱼/快手/抖音线路按 Pure Live 重写。")
            }
            Section("0.1.0 build 5") {
                Text("各站签名线路、封面加载、全屏横屏；虎牙/快手弹幕。")
            }
            Section("0.1.0 build 4") {
                Text("首版：五站推荐、分类、搜索、收藏、历史。")
            }
        }
        .navigationTitle("更新日志")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Third-party code this app builds on, and its licenses.
struct LicensesView: View {
    private struct Entry {
        var name: String
        var license: String
        var url: String
    }

    private let entries = [
        Entry(name: "Pure Live", license: "AGPL-3.0", url: "https://github.com/wzgrx/PureLive"),
        Entry(name: "MPVKit (libmpv)", license: "LGPL-3.0", url: "https://github.com/mpvkit/MPVKit"),
    ]

    var body: some View {
        List(entries, id: \.name) { entry in
            Button {
                if let url = URL(string: entry.url) {
                    UIApplication.shared.open(url)
                }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                        Text(entry.license)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("开源许可与致谢")
        .navigationBarTitleDisplayMode(.inline)
    }
}
