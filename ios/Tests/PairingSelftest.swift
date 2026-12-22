import Foundation

func runPairingSelftest(_ check: (Bool, String) -> Void) {
    // 扫码 / 点链接打开 App：只有 rsnode://pair 链接才预填，别的 URL 一律不碰（不自动应用，用户确认后才写入）。
    do {
        let link = "rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&name=Mini2&token=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
        check(PairingLink.prefillText(for: URL(string: link)!) == link, "rsnode://pair 链接应原样预填")
        check(PairingLink.prefillText(for: URL(string: "https://example.com/pair?v=1")!) == nil, "非 rsnode 链接不预填")
        check(PairingLink.prefillText(for: URL(string: "rsnode://other?v=1")!) == nil, "rsnode 非 pair 路径不预填")
        check(PairingLink.prefillText(for: URL(string: "RSNODE://PAIR?v=1")!) != nil, "scheme/host 大小写不敏感")
        check(PairingLink.prefillText(for: URL(string: "rsnode://pair/anything?v=1")!) == nil,
              "HC-B17：预填必须拒绝非标准 path")
        check(PairingLink.prefillText(for: URL(string: "rsnode://pair?v=1#fragment")!) == nil,
              "HC-B17：预填必须拒绝 fragment")
    }
    let validLink = "rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2"
    let validWithLang = "rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2&src=de&dst=zh"

    if let config = PairingLink.parse(validLink) {
        check(config.id == "node123", "合法链接 id")
        check(config.host == "mini2.tailnet.ts.net", "合法链接 host")
        check(config.port == 8791, "合法链接 port")
        check(config.token == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", "合法链接 token")
        check(config.name == "Mini2", "合法链接 name")
        check(config.src == "de", "合法链接默认 src")
        check(config.dst == "zh", "合法链接默认 dst")
        check(config.sessionURL.absoluteString == "ws://mini2.tailnet.ts.net:8791/v2/session", "sessionURL 正确")
    } else {
        check(false, "合法链接应解析成功")
    }

    if let config = PairingLink.parse(validWithLang) {
        check(config.src == "de", "带语言参数 src")
        check(config.dst == "zh", "带语言参数 dst")
    } else {
        check(false, "带语言参数的合法链接应解析成功")
    }

    for (label, src, dst) in [
        ("src 大写 DE", "DE", "zh"),
        ("dst 含下划线 zh_CN", "de", "zh_CN"),
        ("src 为空", "", "zh"),
        ("dst 过长", "de", "zhhhh"),
        ("src 尾随换行", "de\n", "zh"),
        ("src 首部空格", " de", "zh"),
        ("dst 尾随空格", "de", "zh "),
        ("dst 控制字符", "de", "zh\u{0000}")
    ] {
        let encodedSrc = src.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? src
        let encodedDst = dst.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? dst
        let invalid = "rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2&src=\(encodedSrc)&dst=\(encodedDst)"
        check(PairingLink.parse(invalid) == nil, "HC-B08：\(label) 的配对链接解析应失败")
    }

    check(PairingLink.parse("rsnode://pair?v=2&id=node123&host=mini2.tailnet.ts.net&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2") == nil, "v≠1 应失败")
    check(PairingLink.parse("rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&name=Mini2") == nil, "缺 tok 应失败")
    check(PairingLink.parse("rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&tok=abc&name=Mini2") == nil, "tok 非 64 位 hex 应失败")
    check(PairingLink.parse("rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdeG&name=Mini2") == nil, "tok 含非 hex 字符 应失败")
    check(PairingLink.parse("rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=0&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2") == nil, "端口 0 应失败")
    check(PairingLink.parse("rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=65536&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2") == nil, "端口 65536 应失败")
    check(PairingLink.parse("rsnode://pair?v=1&id=node123&host=mini2@bad&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2") == nil, "host 含非法字符 @ 应失败")
    check(PairingLink.parse("rsnode://pair?v=1&id=node123&host=mini2 bad&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2") == nil, "host 含空格 应失败")
    check(PairingLink.parse("rsnode://pair/anything?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2") == nil,
          "HC-B17：解析必须拒绝非标准 path")
    check(PairingLink.parse("rsnode://pair?v=1&id=node123&host=mini2.tailnet.ts.net&port=8791&tok=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef&name=Mini2#fragment") == nil,
          "HC-B17：解析必须拒绝 fragment")

    if let config = PairingLink.parse(validLink) {
        let desc = config.displayName
        check(!desc.contains("0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"), "displayName 不含 token")
        let mirror = Mirror(reflecting: config)
        var hasTokenInMirror = false
        for child in mirror.children {
            if child.label == "token" {
                hasTokenInMirror = true
            }
        }
        check(hasTokenInMirror, "NodeConfig 含 token 字段（内部用）")
    }
}
