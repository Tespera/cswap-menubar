+++
mainline = "main"
remote = "origin"
checks = ["swift test"]
check_timeout_min = 15

[targets.release]
default = true
tag = "v{version}"
tag_kind = "annotated"
tag_message = "cswap {version}"
version = "user"
wait = "github-workflow:release.yml"
+++

# cswap 发布配方

推送 `v<版本>` 标签后，CI（`.github/workflows/release.yml`）测试、打包、用「cswap Code Signing」证书签名，并**直接发正式 Release**（没有草稿阶段）。已安装的 App 会在 6 小时内自动更新，所以推标签就等于对所有用户发布。

## 并入主干

直接在 `main` 上提交，一个版本一个提交，标题格式「cswap <版本>：<一句话改动>」。

## 版本号

版本号唯一来源是 `Sources/CswapCore/Version.swift`，打标签前必须已改好，并在 `CHANGELOG.md` 有 `## <版本> — <日期>` 一节；CI 两者对不上会失败。规则见 `CHANGELOG.md` 开头：修 bug 改第三位，加功能或行为有变化改第二位，不兼容改第一位。`tools/package.sh release` 是同一流程的手动版。

## 发布说明

CI 自动取 `CHANGELOG.md` 里本版本那一节作为 Release 说明，不另写。仓库公开：CHANGELOG 和提交里不出现真实邮箱、账号 ID、IP。

## 发布后

- `gh release view v<版本>`：附件应为 `cswap-<版本>.zip` 和 `latest.json` 两个（与上一版相同）。
- `curl -sL https://github.com/Tespera/cswap-menubar/releases/latest/download/latest.json` 的版本号是新版本（App 检查更新读它）。
